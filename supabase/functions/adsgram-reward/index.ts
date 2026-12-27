import { createClient } from "npm:@supabase/supabase-js@2";

function reply(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store" },
  });
}

function constantTimeEqual(a: string, b: string): boolean {
  const x = new TextEncoder().encode(a);
  const y = new TextEncoder().encode(b);
  if (x.length !== y.length) return false;
  let diff = 0;
  for (let i = 0; i < x.length; i++) diff |= x[i] ^ y[i];
  return diff === 0;
}

Deno.serve(async (req: Request) => {
  if (req.method !== "GET") return reply({ error: "Method not allowed" }, 405);
  const expected = Deno.env.get("AQUARIVA_SETUP_SECRET");
  const url = Deno.env.get("SUPABASE_URL");
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!expected || !url || !serviceKey) return reply({ error: "Server configuration is incomplete" }, 500);

  const params = new URL(req.url).searchParams;
  const supplied = params.get("key") ?? "";
  const rawTelegramId = params.get("telegramId") ?? params.get("userid") ?? "";
  if (!constantTimeEqual(supplied, expected)) return reply({ error: "Unauthorized" }, 401);
  if (!/^\d{1,20}$/.test(rawTelegramId)) return reply({ error: "Invalid Telegram user ID" }, 400);
  const telegramId = Number(rawTelegramId);
  if (!Number.isSafeInteger(telegramId) || telegramId <= 0) return reply({ error: "Invalid Telegram user ID" }, 400);

  const db = createClient(url, serviceKey, { auth: { persistSession: false, autoRefreshToken: false } });
  const { data, error } = await db.rpc("complete_aquariva_rewarded_ad_session", { p_telegram_id: telegramId });
  if (error) {
    console.error("AdsGram reward callback failed:", error.message);
    return reply({ error: "Reward processing failed" }, 500);
  }
  return reply({ ok: true, result: data });
});
