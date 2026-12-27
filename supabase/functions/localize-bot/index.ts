const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "content-type, x-aquariva-setup-secret",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

const descriptions = {
  ru: {
    description: "AquaRiva — увлекательная головоломка Water Sort. Переливай жидкости, сортируй цвета, открывай новые уровни и собирай Aqua Coins за прохождение.",
    short_description: "Сортируй жидкости, проходи уровни и собирай Aqua Coins.",
  },
  uk: {
    description: "AquaRiva — захоплива головоломка Water Sort. Переливай рідини, сортуй кольори, відкривай нові рівні та збирай Aqua Coins за проходження.",
    short_description: "Сортуй рідини, проходь рівні та збирай Aqua Coins.",
  },
  en: {
    description: "AquaRiva is a relaxing Water Sort puzzle. Pour liquids, sort colors, unlock new levels, and collect Aqua Coins as you play.",
    short_description: "Sort liquids, complete levels, and collect Aqua Coins.",
  },
} as const;

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json; charset=utf-8" },
  });
}

function constantTimeEqual(left: string, right: string): boolean {
  const a = new TextEncoder().encode(left);
  const b = new TextEncoder().encode(right);
  let mismatch = a.length ^ b.length;
  const length = Math.max(a.length, b.length);
  for (let i = 0; i < length; i++) mismatch |= (a[i] ?? 0) ^ (b[i] ?? 0);
  return mismatch === 0;
}

async function telegramCall(token: string, method: string, payload: Record<string, unknown>): Promise<void> {
  const response = await fetch(`https://api.telegram.org/bot${token}/${method}`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(payload),
  });
  const result = await response.json().catch(() => null) as { ok?: boolean; description?: string } | null;
  if (!response.ok || !result?.ok) {
    throw new Error(`Telegram ${method} failed: ${result?.description ?? response.statusText}`);
  }
}

Deno.serve(async (request: Request) => {
  if (request.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (request.method !== "POST") return json({ error: "Method not allowed" }, 405);

  const expectedSecret = Deno.env.get("AQUARIVA_SETUP_SECRET") ?? "";
  const botToken = Deno.env.get("TELEGRAM_BOT_TOKEN") ?? "";
  if (expectedSecret.length < 32 || !botToken) {
    return json({ error: "Required server secrets are not configured" }, 500);
  }

  const suppliedSecret = request.headers.get("x-aquariva-setup-secret") ?? "";
  if (!constantTimeEqual(suppliedSecret, expectedSecret)) {
    return json({ error: "Unauthorized" }, 401);
  }

  try {
    await telegramCall(botToken, "setMyDescription", { description: descriptions.en.description });
    await telegramCall(botToken, "setMyShortDescription", { short_description: descriptions.en.short_description });

    for (const language of ["ru", "uk", "en"] as const) {
      const localized = descriptions[language];
      await telegramCall(botToken, "setMyDescription", { language_code: language, description: localized.description });
      await telegramCall(botToken, "setMyShortDescription", { language_code: language, short_description: localized.short_description });
    }

    return json({ ok: true, configured_languages: ["ru", "uk", "en"], fallback_language: "en" });
  } catch (error) {
    console.error("Telegram bot localization failed:", error);
    return json({ error: "Telegram rejected one or more localization settings" }, 502);
  }
});