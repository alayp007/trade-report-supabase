-- Run after setup in the same test project. Creates a sample account only.
begin;

do $$
declare
  sample_code constant text := 'TEST-MANUAL';
  sample_trader uuid;
  sample_firm uuid;
  sample_account uuid;
  sample_cycle uuid;
begin
  if exists (select 1 from public.accounts where account_code = sample_code) then
    return;
  end if;

  insert into public.traders (trader_code, display_name)
  values (sample_code, 'Manual Pilot (Test)') returning id into sample_trader;

  insert into public.prop_firms (firm_code, name)
  values (sample_code, 'Manual Pilot Firm (Test)') returning id into sample_firm;

  insert into public.accounts (account_code, trader_id, firm_id, account_size)
  values (sample_code, sample_trader, sample_firm, 10000) returning id into sample_account;

  insert into public.account_cycles (account_id)
  values (sample_account) returning id into sample_cycle;

  insert into public.phases
    (cycle_id, phase_code, phase_type, phase_order, status, starting_balance, target_balance, activated_at)
  values (sample_cycle, 'P1', 'evaluation_1', 1, 'active', 10000, 10800, now());
end $$;

commit;

select a.account_code, p.id as phase_id
from public.accounts a
join public.account_cycles c on c.account_id = a.id and c.cycle_number = 1
join public.phases p on p.cycle_id = c.id and p.phase_code = 'P1'
where a.account_code = 'TEST-MANUAL';
