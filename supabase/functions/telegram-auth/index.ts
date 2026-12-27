import { createClient } from "npm:@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

function response(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json; charset=utf-8" },
  });
}

function toHex(bytes: Uint8Array): string {
  return [...bytes].map(byte => byte.toString(16).padStart(2, "0")).join("");
}

async function hmac(keyBytes: Uint8Array, data: string): Promise<Uint8Array> {
  const key = await crypto.subtle.importKey(
    "raw",
    keyBytes,
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  return new Uint8Array(await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(data)));
}

async function verifyTelegramInitData(initData: string, botToken: string): Promise<Record<string, string> | null> {
  if (!initData || initData.length > 8192) return null;
  const params = new URLSearchParams(initData);
  const receivedHash = params.get("hash") ?? "";
  if (!/^[a-f0-9]{64}$/i.test(receivedHash)) return null;

  const authDate = Number(params.get("auth_date"));
  const now = Math.floor(Date.now() / 1000);
  if (!Number.isInteger(authDate) || authDate > now + 60 || now - authDate > 86400) return null;

  const entries = [...params.entries()]
    .filter(([key]) => key !== "hash")
    .sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0));
  const dataCheckString = entries.map(([key, value]) => key + "=" + value).join("\n");

  // Telegram Mini Apps validation: HMAC_SHA256(key="WebAppData", data=bot_token),
  // then HMAC_SHA256(key=secret_key, data=data_check_string).
  const secretKey = await hmac(new TextEncoder().encode("WebAppData"), botToken);
  const calculatedHash = toHex(await hmac(secretKey, dataCheckString));
  const a = new TextEncoder().encode(calculatedHash);
  const b = new TextEncoder().encode(receivedHash.toLowerCase());
  if (a.length !== b.length) return null;
  let mismatch = 0;
  for (let i = 0; i < a.length; i++) mismatch |= a[i] ^ b[i];
  if (mismatch !== 0) return null;

  return Object.fromEntries(params.entries());
}

Deno.serve(async (request: Request) => {
  if (request.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (request.method !== "POST") return response({ error: "Method not allowed" }, 405);

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  const botToken = Deno.env.get("TELEGRAM_BOT_TOKEN");
  if (!supabaseUrl || !serviceRoleKey || !botToken) {
    return response({ error: "Server configuration is incomplete" }, 500);
  }

  let body: { initData?: string; action?: string; legacy?: { level?: number; coins?: number } };
  try {
    body = await request.json();
  } catch {
    return response({ error: "Invalid JSON body" }, 400);
  }

  const verified = await verifyTelegramInitData(body.initData ?? "", botToken);
  if (!verified) return response({ error: "Telegram authorization data is invalid or expired" }, 401);

  let telegramUser: {
    id?: number;
    username?: string;
    first_name?: string;
    last_name?: string;
  };
  try {
    telegramUser = JSON.parse(verified.user ?? "null");
  } catch {
    return response({ error: "Telegram user payload is invalid" }, 401);
  }

  if (!telegramUser || typeof telegramUser.id !== "number" || !Number.isSafeInteger(telegramUser.id) || telegramUser.id <= 0) {
    return response({ error: "Telegram user ID is missing" }, 401);
  }

  const supabase = createClient(supabaseUrl, serviceRoleKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const telegramId = String(telegramUser.id);
  const displayName = [telegramUser.first_name, telegramUser.last_name].filter(Boolean).join(" ").slice(0, 120) || null;

  const { data: existingPlayer } = await supabase
    .from("players").select("id").eq("telegram_id", telegramId).maybeSingle();

  const { data: player, error: playerError } = await supabase
    .from("players")
    .upsert(
      { telegram_id: telegramId, username: telegramUser.username ?? null, display_name: displayName, updated_at: new Date().toISOString() },
      { onConflict: "telegram_id" },
    )
    .select("id,telegram_id,username,display_name")
    .single();

  if (playerError || !player) {
    console.error("Player upsert failed:", playerError?.message ?? "No player returned");
    return response({ error: "Unable to initialize player profile" }, 500);
  }

  const { error: progressError } = await supabase
    .from("player_progress")
    .upsert({ player_id: player.id }, { onConflict: "player_id", ignoreDuplicates: true });

  if (progressError) {
    console.error("Progress initialization failed:", progressError.message);
    return response({ error: "Unable to initialize player progress" }, 500);
  }

  if (body.action === "reset_progress") {
    // Reset game progression only. Keep wallets, paid purchases, inventory, VIP,
    // daily/mission reward ledgers and chest counters intact to prevent reward farming.
    const { error: sessionsError } = await supabase
      .from("game_sessions").delete().eq("player_id", player.id);
    if (sessionsError) {
      console.error("Game session reset failed:", sessionsError.message);
      return response({ error: "Unable to reset active game sessions" }, 500);
    }

    const { error: completionsError } = await supabase
      .from("level_completions").delete().eq("player_id", player.id);
    if (completionsError) {
      console.error("Level history reset failed:", completionsError.message);
      return response({ error: "Unable to reset level history" }, 500);
    }

    const { data: resetProgress, error: resetError } = await supabase
      .from("player_progress")
      .update({ current_level: 1, best_level: 0, updated_at: new Date().toISOString() })
      .eq("player_id", player.id)
      .select("current_level,best_level,aqua_coins")
      .single();
    if (resetError || !resetProgress) {
      console.error("Player progress reset failed:", resetError?.message ?? "No progress returned");
      return response({ error: "Unable to reset player progress" }, 500);
    }

    return response({ player, progress: resetProgress, reset: true });
  }

  if (!existingPlayer) {
    // Never trust client-side level progress during account creation.
    // Every new Telegram account starts at level 1; only server-verified wins advance it.
    const legacyCoins = Number.isInteger(body.legacy?.coins) ? Math.max(0, Math.min(100000, Number(body.legacy?.coins))) : 100;
    const { error: migrationError } = await supabase.from("player_progress")
      .update({ current_level: 1, best_level: 0, aqua_coins: legacyCoins, updated_at: new Date().toISOString() })
      .eq("player_id", player.id);
    if (migrationError) {
      console.error("Legacy progress import failed:", migrationError.message);
      return response({ error: "Unable to initialize legacy progress" }, 500);
    }
  }

  const { data: progress, error: readError } = await supabase
    .from("player_progress")
    .select("current_level,best_level,aqua_coins")
    .eq("player_id", player.id)
    .single();

  if (readError || !progress) {
    console.error("Progress read failed:", readError?.message ?? "No progress returned");
    return response({ error: "Unable to load player progress" }, 500);
  }

  return response({ player, progress });
});
