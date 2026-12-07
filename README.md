# Trade Report Supabase

Supabase database for prop-firm trade reporting, account cycles, phase tracking, and daily balances.

The database links each trader to their purchased accounts, each account to its cycles, and each cycle to its phases. A reset can use a new cycle under the same account and preserve the earlier reports. Two phases can have reports on the same trading date. Corrections are saved as new submissions, and a database view shows the latest report for each phase and date.

## Set up a test project

Run these files in the Supabase SQL Editor, one query at a time.

1. [Database setup](prop_firm_supabase_setup.sql) creates the schema in a fresh project.
2. [Database test](prop_firm_supabase_test.sql) checks same-day phase reports, corrections, and duplicate WhatsApp deliveries. Look for `PASS` in the results. The test rolls back its sample rows.
3. [Manual pilot](prop_firm_manual_pilot.sql) creates a reusable `TEST-MANUAL` account and returns its Phase 1 ID.

## Enter a report manually

In **Table Editor → balance_records**, insert a row with the pilot `phase_id`, a `trading_date` in `YYYY-MM-DD` format, a `closing_balance`, a `trade_count`, and `source` set to `manual`. Check the result in `latest_daily_balances`.

To correct a report, insert a new row with the same phase and date and set `is_correction` to `true`. The latest view shows the correction, and `balance_records` keeps both submissions.

## Automation status

Manual reporting is the current workflow. WhatsApp intake, trader and phase selection, reminders, and the Google Sheets reporting sync are separate integration work.
