# WhatsApp trade report intake

This integration uses Meta WhatsApp Cloud API and a Supabase Edge Function. Each trader sends a direct text message to the business number.

```text
P1 10250.50 3
```

Send the phase code, closing balance, and number of trades. Phase codes are case-insensitive. Use a plain decimal balance without currency symbols or commas. Enter `0` on days with no trades. The trading date comes from the original WhatsApp message timestamp in Asia/Kolkata.

With AI extraction enabled, traders can also write “Phase 1, closed at 10,250.50, took 3 trades.” The AI can capture explicitly stated realised profit or loss as well. Missing phase, balance, or trade count prevents a write. The short format is parsed locally. For free text, the Edge Function sends the message text to OpenAI for extraction. The webhook supplies the sender and timestamp directly to Supabase.

A sender must match an active trader's `whatsapp_number` in international format, including the leading `+`. Each trader has one assigned WhatsApp reporting account. That account must belong to the trader and have an active cycle and eligible phase. Each accepted message creates one row in `balance_records`. Meta retries use the same message ID and create no additional row. A new message for the same phase and date creates a separate submission, and `latest_daily_balances` shows the latest one by send time.

## Connect Supabase and Meta

1. Run `prop_firm_whatsapp_setup.sql` in the SQL Editor of the existing Supabase project. Assign the sender's number and reporting account using the SQL below. Substitute the real number, trader code, and account code. Confirm the statement returns one row. For a Meta test number, register the pilot sender in Meta's test environment.

   ```sql
   update public.traders t
   set whatsapp_number = '+919876543210',
       whatsapp_report_account_id = a.id
   from public.accounts a
   where t.trader_code = 'TEST-MANUAL'
     and a.account_code = 'TEST-MANUAL'
     and a.trader_id = t.id
   returning t.trader_code, a.account_code;
   ```
2. Set `WHATSAPP_APP_SECRET`, `WHATSAPP_VERIFY_TOKEN`, and `WHATSAPP_PHONE_NUMBER_ID` as Edge Function secrets in that project. Use the Meta app secret, a random token you generate, and Meta's Phone Number ID respectively. The function uses the Supabase-provided `SUPABASE_URL` and legacy `SUPABASE_SERVICE_ROLE_KEY`.

   Set `OPENAI_API_KEY` as an Edge Function secret to enable free-text reports. The default extraction model is `gpt-4.1-mini`. Set `OPENAI_TRADE_REPORT_MODEL` to use another model that supports Structured Outputs. [OpenAI Structured Outputs](https://developers.openai.com/api/docs/guides/structured-outputs?api-mode=responses)
3. From the workspace root, deploy with the Supabase CLI after signing in. Meta uses its own webhook signature for POST requests and the shared verification token for the GET handshake.

   ```powershell
   supabase functions deploy whatsapp-trade-report --project-ref <PROJECT_REF> --no-verify-jwt
   ```

4. In the Meta app's WhatsApp webhook settings, set the callback to `https://<PROJECT_REF>.supabase.co/functions/v1/whatsapp-trade-report` and enter the same verification token. Subscribe to the `messages` field and ensure the Meta app is subscribed to the WhatsApp Business Account that owns the number. [Meta webhook documentation](https://developers.secure.facebook.com/docs/graph-api/webhooks/getting-started)
5. Send a short-format report and, if AI is enabled, a free-text report from the registered pilot trader. Confirm the date, balance, trade count, trader, phase, and any explicitly supplied realised profit.

   ```sql
   select phase_id, trading_date, closing_balance, trade_count, realised_profit,
          submitted_by_trader_id, source_message_id
   from public.balance_records
   where source = 'whatsapp'
   order by submission_order desc
   limit 10;
   ```

Use `public.daily_balance_changes` to see the balance change from the last reported close in the same phase. The first report uses the phase starting balance. If dates are skipped, the change covers the reporting gap. The view recomputes when a report arrives late or a correction becomes the latest report for its date. Balance change and firm-reported realised profit are separate fields.

The webhook records inbound text reports. Check the Edge Function logs for incomplete, ambiguous, and ineligible submissions. Traders receive no automated WhatsApp reply.
