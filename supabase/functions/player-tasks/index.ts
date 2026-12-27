import { createClient } from "npm:@supabase/supabase-js@2";
const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
function response(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: { ...corsHeaders, "Content-Type": "application/json; charset=utf-8" } });
}
function toHex(bytes: Uint8Array): string { return [...bytes].map(byte => byte.toString(16).padStart(2, "0")).join(""); }
async function hmac(keyBytes: Uint8Array, data: string): Promise<Uint8Array> {
  const key = await crypto.subtle.importKey("raw", keyBytes, { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  return new Uint8Array(await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(data)));
}
async function verifyInitData(initData: string, botToken: string): Promise<Record<string, string> | null> {
  if (!initData || initData.length > 8192) return null;
  const params = new URLSearchParams(initData), hash = params.get("hash") ?? "";
  if (!/^[a-f0-9]{64}$/i.test(hash)) return null;
  const authDate = Number(params.get("auth_date")), now = Math.floor(Date.now() / 1000);
  if (!Number.isInteger(authDate) || authDate > now + 60 || now - authDate > 86400) return null;
  const dataCheck = [...params.entries()].filter(([key]) => key !== "hash").sort(([a],[b]) => a < b ? -1 : a > b ? 1 : 0).map(([k,v]) => k + "=" + v).join("\n");
  const secret = await hmac(new TextEncoder().encode("WebAppData"), botToken);
  const calculated = toHex(await hmac(secret, dataCheck));
  const a = new TextEncoder().encode(calculated), b = new TextEncoder().encode(hash.toLowerCase());
  if (a.length !== b.length) return null;
  let mismatch = 0; for (let i=0;i<a.length;i++) mismatch |= a[i] ^ b[i];
  return mismatch === 0 ? Object.fromEntries(params.entries()) : null;
}
Deno.serve(async request => {
  if (request.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (request.method !== "POST") return response({ error: "Method not allowed" }, 405);
  const url = Deno.env.get("SUPABASE_URL"), serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY"), botToken = Deno.env.get("TELEGRAM_BOT_TOKEN");
  if (!url || !serviceKey || !botToken) return response({ error: "Server configuration is incomplete" }, 500);
  let body: { initData?: string; claimKey?: string; verifyGroupSubscription?: boolean };
  try { body = await request.json(); } catch { return response({ error: "Invalid JSON body" }, 400); }
  const verified = await verifyInitData(body.initData ?? "", botToken);
  if (!verified) return response({ error: "Telegram authorization data is invalid or expired" }, 401);
  let user: { id?: number };
  try { user = JSON.parse(verified.user ?? "null"); } catch { return response({ error: "Invalid Telegram user" }, 401); }
  if (!user || typeof user.id !== "number" || !Number.isSafeInteger(user.id) || user.id <= 0) return response({ error: "Telegram user ID is missing" }, 401);
  const supabase = createClient(url, serviceKey, { auth: { persistSession: false, autoRefreshToken: false } });
  const { data: player, error: playerError } = await supabase.from("players").select("id").eq("telegram_id", String(user.id)).maybeSingle();
  if (playerError || !player) return response({ error: "Player profile not found" }, 404);
  let groupSubscriptionClaim: { awarded: boolean; reward: number } | null = null;
  if (body.verifyGroupSubscription === true) {
    let telegramResult: any;
    try {
      const telegramResponse = await fetch(
        "https://api.telegram.org/bot" + botToken + "/getChatMember?chat_id=" +
        encodeURIComponent("@AquaRiva_game") + "&user_id=" + String(user.id)
      );
      telegramResult = await telegramResponse.json();
      if (!telegramResponse.ok || telegramResult?.ok !== true) {
        console.error("Telegram getChatMember failed:", telegramResult?.description ?? telegramResponse.status);
        return response({ error: "Не удалось проверить подписку. Добавьте @AquaRivaBot администратором группы @AquaRiva_game." }, 503);
      }
    } catch (error) {
      console.error("Telegram membership request failed:", error);
      return response({ error: "Telegram временно недоступен. Попробуйте проверить подписку ещё раз." }, 503);
    }
    const member = telegramResult.result;
    const isMember = member?.status === "creator" || member?.status === "administrator" ||
      member?.status === "member" || (member?.status === "restricted" && member?.is_member === true);
    if (!isMember) {
      return response({ error: "Сначала подпишитесь на группу, затем нажмите «Проверить»." }, 409);
    }
    const { data, error } = await supabase.rpc("claim_aquariva_group_subscription", { p_player_id: player.id });
    if (error) {
      console.error("Group subscription reward failed:", error.message);
      return response({ error: "Не удалось начислить награду. Попробуйте ещё раз." }, 500);
    }
    groupSubscriptionClaim = data as { awarded: boolean; reward: number };
  }
  let claim: { awarded: boolean; reward: number } | null = null;
  if (body.claimKey !== undefined) {
    if (typeof body.claimKey !== "string" || !["daily_1_level","daily_3_levels","weekly_5_levels"].includes(body.claimKey)) return response({ error: "Unknown mission" }, 400);
    const { data, error } = await supabase.rpc("claim_aquariva_mission", { p_player_id: player.id, p_mission_key: body.claimKey });
    if (error) {
      if (error.message.includes("Mission requirements not met")) return response({ error: "Mission requirements not met" }, 409);
      console.error("Mission claim failed:", error.message);
      return response({ error: "Unable to claim mission" }, 500);
    }
    claim = data as { awarded: boolean; reward: number };
  }
  const [{ data: tasks, error: tasksError }, { data: progress, error: progressError }, { data: groupClaim, error: groupClaimError }] = await Promise.all([
    supabase.rpc("get_aquariva_tasks", { p_player_id: player.id }),
    supabase.from("player_progress").select("current_level,best_level,aqua_coins").eq("player_id", player.id).single(),
    supabase.from("group_subscription_claims").select("player_id").eq("player_id", player.id).maybeSingle(),
  ]);
  if (tasksError || progressError || groupClaimError || !progress) return response({ error: "Unable to load tasks and progress" }, 500);
  return response({
    ok: true,
    claim,
    groupSubscriptionClaim,
    groupSubscription: { claimed: !!groupClaim, reward: 50 },
    tasks,
    progress,
  });
});