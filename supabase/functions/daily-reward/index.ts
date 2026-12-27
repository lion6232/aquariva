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
  const key = await crypto.subtle.importKey("raw", keyBytes, { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  return new Uint8Array(await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(data)));
}
async function verifyInitData(initData: string, botToken: string): Promise<Record<string, string> | null> {
  if (!initData || initData.length > 8192) return null;
  const params = new URLSearchParams(initData);
  const hash = params.get("hash") ?? "";
  if (!/^[a-f0-9]{64}$/i.test(hash)) return null;
  const authDate = Number(params.get("auth_date"));
  const now = Math.floor(Date.now() / 1000);
  if (!Number.isInteger(authDate) || authDate > now + 60 || now - authDate > 86400) return null;
  const dataCheck = [...params.entries()].filter(([key]) => key !== "hash")
    .sort(([a], [b]) => a < b ? -1 : a > b ? 1 : 0)
    .map(([key, value]) => key + "=" + value).join("\n");
  const secret = await hmac(new TextEncoder().encode("WebAppData"), botToken);
  const calculated = toHex(await hmac(secret, dataCheck));
  const a = new TextEncoder().encode(calculated), b = new TextEncoder().encode(hash.toLowerCase());
  if (a.length !== b.length) return null;
  let mismatch = 0;
  for (let i = 0; i < a.length; i++) mismatch |= a[i] ^ b[i];
  return mismatch === 0 ? Object.fromEntries(params.entries()) : null;
}

Deno.serve(async request => {
  if (request.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (request.method !== "POST") return response({ error: "Method not allowed" }, 405);

  const url = Deno.env.get("SUPABASE_URL");
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  const botToken = Deno.env.get("TELEGRAM_BOT_TOKEN");
  if (!url || !serviceKey || !botToken) return response({ error: "Server configuration is incomplete" }, 500);

  let body: { initData?: string; claim?: boolean };
  try { body = await request.json(); } catch { return response({ error: "Invalid JSON body" }, 400); }
  if (typeof body.claim !== "boolean") return response({ error: "Claim flag is required" }, 400);

  const verified = await verifyInitData(body.initData ?? "", botToken);
  if (!verified) return response({ error: "Telegram authorization data is invalid or expired" }, 401);
  let user: { id?: number };
  try { user = JSON.parse(verified.user ?? "null"); } catch { return response({ error: "Invalid Telegram user" }, 401); }
  if (!user || typeof user.id !== "number" || !Number.isSafeInteger(user.id) || user.id <= 0) {
    return response({ error: "Telegram user ID is missing" }, 401);
  }

  const supabase = createClient(url, serviceKey, { auth: { persistSession: false, autoRefreshToken: false } });
  const { data: player, error: playerError } = await supabase
    .from("players").select("id").eq("telegram_id", String(user.id)).maybeSingle();
  if (playerError || !player) return response({ error: "Player profile not found" }, 404);

  if (body.claim) {
    const { data, error } = await supabase.rpc("claim_aquariva_daily_reward", {
      p_player_id: player.id,
      p_reward: 25,
    });
    if (error || !Array.isArray(data) || !data[0]) {
      console.error("Daily reward RPC failed:", error?.message ?? "No result");
      return response({ error: "Unable to claim daily reward" }, 500);
    }
    const result = data[0];
    const { data: progress, error: progressError } = await supabase
      .from("player_progress").select("current_level,best_level,aqua_coins")
      .eq("player_id", player.id).single();
    if (progressError || !progress) return response({ error: "Unable to read player progress" }, 500);
    return response({
      ok: true,
      awarded: result.awarded,
      reward: result.reward,
      rewardDate: result.reward_date,
      progress,
    });
  }

  const today = new Date().toISOString().slice(0, 10);
  const { data: claim, error: claimError } = await supabase
    .from("daily_reward_claims").select("reward_date,amount")
    .eq("player_id", player.id).eq("reward_date", today).maybeSingle();
  if (claimError) return response({ error: "Unable to read daily reward status" }, 500);
  const nextClaimAt = new Date(Date.UTC(
    new Date().getUTCFullYear(),
    new Date().getUTCMonth(),
    new Date().getUTCDate() + 1,
  )).toISOString();
  return response({
    ok: true,
    claimedToday: Boolean(claim),
    reward: claim?.amount ?? 25,
    rewardDate: today,
    nextClaimAt,
  });
});