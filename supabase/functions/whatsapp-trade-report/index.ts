import { createWebhook } from "./webhook.mjs";
import { createExtractor } from "./extract.mjs";

function required(name: string): string {
  const value = Deno.env.get(name);
  if (!value) throw new Error(`Missing configuration: ${name}`);
  return value;
}

const databaseUrl = required("SUPABASE_URL");
const serviceKey = required("SUPABASE_SERVICE_ROLE_KEY");
const openaiKey = Deno.env.get("OPENAI_API_KEY");

Deno.serve(createWebhook({
  appSecret: required("WHATSAPP_APP_SECRET"),
  verifyToken: required("WHATSAPP_VERIFY_TOKEN"),
  phoneNumberId: required("WHATSAPP_PHONE_NUMBER_ID"),
  extract: openaiKey
    ? createExtractor({ apiKey: openaiKey, model: Deno.env.get("OPENAI_TRADE_REPORT_MODEL") || "gpt-4.1-mini" })
    : undefined,
  async record(report: Record<string, string | number | null>) {
    const response = await fetch(`${databaseUrl}/rest/v1/rpc/record_whatsapp_trade_report`, {
      method: "POST",
      headers: {
        apikey: serviceKey,
        Authorization: `Bearer ${serviceKey}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify(report),
      signal: AbortSignal.timeout(8000),
    });
    if (!response.ok) throw new Error(`Trade report RPC failed (${response.status})`);
    return await response.json();
  },
}));
