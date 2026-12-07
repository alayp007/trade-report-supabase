-- Run after prop_firm_supabase_setup.sql in a test project.
-- All sample rows are rolled back, even when the checks pass.
begin;

do $$
declare
  test_trader uuid;
  test_firm uuid;
  test_account uuid;
  test_cycle uuid;
  first_phase uuid;
  second_phase uuid;
  report_date constant date := date '2026-12-07';
  fixture_code constant text := 'TEST-' || gen_random_uuid()::text;
begin
  insert into public.traders (trader_code, display_name)
  values (fixture_code, 'Test trader') returning id into test_trader;

  insert into public.prop_firms (firm_code, name)
  values (fixture_code, fixture_code) returning id into test_firm;

  insert into public.accounts (account_code, trader_id, firm_id, account_size)
  values (fixture_code, test_trader, test_firm, 10000) returning id into test_account;

  insert into public.account_cycles (account_id)
  values (test_account) returning id into test_cycle;

  insert into public.phases
    (cycle_id, phase_code, phase_type, phase_order, status, starting_balance)
  values (test_cycle, 'P1', 'evaluation_1', 1, 'passed', 10000)
  returning id into first_phase;

  insert into public.phases
    (cycle_id, phase_code, phase_type, phase_order, status, starting_balance)
  values (test_cycle, 'P2', 'evaluation_2', 2, 'active', 10000)
  returning id into second_phase;

  insert into public.balance_records
    (phase_id, trading_date, closing_balance, trade_count, source, source_message_id)
  values
    (first_phase, report_date, 10800, 1, 'whatsapp', fixture_code || '-p1'),
    (second_phase, report_date, 10080, 2, 'whatsapp', fixture_code || '-p2');

  -- The second copy simulates WhatsApp delivering the same correction twice.
  insert into public.balance_records
    (phase_id, trading_date, closing_balance, trade_count, source, source_message_id, is_correction)
  values
    (second_phase, report_date, 10120, 3, 'whatsapp', fixture_code || '-correction', true),
    (second_phase, report_date, 10120, 3, 'whatsapp', fixture_code || '-correction', true)
  on conflict (source, source_message_id) where source_message_id is not null do nothing;

  if (select count(*) from public.balance_records where phase_id in (first_phase, second_phase)) <> 3
     or (select count(*) from public.latest_daily_balances where phase_id in (first_phase, second_phase)) <> 2
     or not exists (
       select 1 from public.latest_daily_balances
       where phase_id = first_phase and trading_date = report_date
         and closing_balance = 10800 and trade_count = 1
     )
     or not exists (
       select 1 from public.latest_daily_balances
       where phase_id = second_phase and trading_date = report_date
         and closing_balance = 10120 and trade_count = 3
     ) then
    raise exception 'Same-day phase correction or WhatsApp retry check failed';
  end if;
end $$;

select 'PASS: both phase reports stayed separate and the duplicate correction was ignored' as result;
rollback;
