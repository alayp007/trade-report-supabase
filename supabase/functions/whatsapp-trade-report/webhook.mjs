const encoder = new TextEncoder();
const reportPattern = /^([A-Za-z0-9_-]{1,64})\s+([0-9]{1,12}(?:\.[0-9]{1,2})?)\s+([0-9]{1,10})$/;

function validateReport(phase, balance, tradeCount, profit) {
  if (typeof phase !== "string" || !/^[A-Za-z0-9_-]{1,64}$/.test(phase) ||
      typeof balance !== "string" || !/^\d{1,12}(?:\.\d{1,2})?$/.test(balance) ||
      !Number.isInteger(tradeCount) || tradeCount < 0 || tradeCount > 2147483647 ||
      (profit !== null && (typeof profit !== "string" || !/^-?\d{1,12}(?:\.\d{1,2})?$/.test(profit)))) {
    return null;
  }
  return { p_phase: phase, p_balance: balance, p_trade_count: tradeCount, p_realised_profit: profit };
}

export function parseReport(body) {
  if (typeof body !== "string" || body.length > 256) return null;
  const match = reportPattern.exec(body.trim());
  if (!match) return null;

  const [, phase, balance, count] = match;
  return validateReport(phase, balance, Number(count), null);
}

export function createWebhook({ appSecret, verifyToken, phoneNumberId, extract, record }) {
  const algorithm = { name: "HMAC", hash: "SHA-256" };
  const key = crypto.subtle.importKey("raw", encoder.encode(appSecret), algorithm, false, ["verify"]);

  return async function webhook(request) {
    if (request.method === "GET") {
      const query = new URL(request.url).searchParams;
      const challenge = query.get("hub.challenge");
      if (query.get("hub.mode") !== "subscribe" || !challenge ||
          query.get("hub.verify_token") !== verifyToken) return new Response(null, { status: 403 });
      return new Response(challenge);
    }
    if (request.method !== "POST") return new Response(null, { status: 405 });

    const signature = /^sha256=([a-f0-9]{64})$/i.exec(request.headers.get("x-hub-signature-256") ?? "");
    if (!signature) return new Response(null, { status: 401 });
    const bytes = await request.arrayBuffer();
    const digest = Uint8Array.from(signature[1].match(/../g), (hex) => parseInt(hex, 16));
    if (!await crypto.subtle.verify(algorithm, await key, digest, bytes)) {
      return new Response(null, { status: 401 });
    }

    let payload;
    try {
      payload = JSON.parse(new TextDecoder().decode(bytes));
    } catch {
      return new Response(null, { status: 400 });
    }

    if (payload?.object !== "whatsapp_business_account") return new Response("OK");
    try {
      for (const entry of payload.entry ?? []) {
        for (const change of entry.changes ?? []) {
          const value = change.value;
          if (change.field !== "messages" || value?.metadata?.phone_number_id !== phoneNumberId) continue;
          for (const message of value.messages ?? []) {
            if (message.type !== "text" || typeof message.from !== "string" ||
                !/^[1-9][0-9]{1,14}$/.test(message.from) ||
                typeof message.id !== "string" || !/^wamid\.[\x21-\x7E]{1,512}$/.test(message.id)) continue;
            const body = message.text?.body?.trim();
            if (!body || body.length > 1000 || typeof message.timestamp !== "string" ||
                !/^[1-9][0-9]{0,9}$/.test(message.timestamp)) {
              console.warn("Malformed trade report");
              continue;
            }

            let report = parseReport(body);
            if (!report && extract) {
              const fields = await extract(body);
              if (fields) report = validateReport(fields.phase, fields.balance, fields.trade_count, fields.realised_profit);
            }
            if (!report) {
              console.warn("Incomplete or ambiguous trade report");
              continue;
            }

            const result = await record({
              ...report,
              p_sender: `+${message.from}`,
              p_message_id: message.id,
              p_sent_at: new Date(Number(message.timestamp) * 1000).toISOString(),
            });
            if (result === "ineligible") console.warn("Ineligible trade report");
            else if (result !== "recorded" && result !== "duplicate") throw new Error("Unexpected RPC result");
          }
        }
      }
    } catch {
      console.error("WhatsApp trade report webhook processing failed");
      return new Response(null, { status: 503 });
    }
    return new Response("OK");
  };
}
