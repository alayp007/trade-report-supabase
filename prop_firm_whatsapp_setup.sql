begin;

alter table public.traders
  add column if not exists whatsapp_report_account_id uuid references public.accounts(id);

-- Preserve any earlier balance-only WhatsApp rows with unknown trade activity.
alter table public.balance_records alter column trade_count drop not null;
alter table public.balance_records drop constraint if exists balance_records_trade_count_required;
alter table public.balance_records add constraint balance_records_trade_count_required
  check (source = 'whatsapp' or trade_count is not null);

drop function if exists public.record_whatsapp_trade_report(
  text, text, text, text, date, numeric, integer, numeric
);
drop function if exists public.record_whatsapp_trade_report(
  text, text, text, timestamptz, numeric
);
drop function if exists public.record_whatsapp_trade_report(
  text, text, text, timestamptz, numeric, integer
);

create or replace function public.record_whatsapp_trade_report(
  p_sender text,
  p_message_id text,
  p_phase text,
  p_sent_at timestamptz,
  p_balance numeric,
  p_trade_count integer,
  p_realised_profit numeric
) returns text
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_trader uuid;
  v_phase uuid;
  v_record uuid;
  v_date date := (p_sent_at at time zone 'Asia/Kolkata')::date;
begin
  if p_trade_count is null or p_trade_count < 0 then
    raise exception 'Trade count must be a nonnegative integer';
  end if;

  if exists (
    select 1 from public.balance_records
    where source = 'whatsapp' and source_message_id = p_message_id
  ) then
    return 'duplicate';
  end if;

  select t.id, p.id into v_trader, v_phase
  from public.traders t
  join public.accounts a on a.id = t.whatsapp_report_account_id and a.trader_id = t.id
  join public.account_cycles c on c.account_id = a.id
  join public.phases p on p.cycle_id = c.id
  where t.whatsapp_number = p_sender and t.is_active
    and a.status = 'active'
    and c.status = 'active' and upper(p.phase_code) = upper(p_phase)
    and p.status in ('active', 'target_reached_pending_confirmation')
    and v_date >= (coalesce(p.activated_at, p.created_at) at time zone 'Asia/Kolkata')::date
    and v_date <= (now() at time zone 'Asia/Kolkata')::date
  for share of t, a, c, p;

  if not found then
    return 'ineligible';
  end if;

  insert into public.balance_records (
    phase_id, trading_date, submitted_at, closing_balance, trade_count,
    realised_profit, submitted_by_trader_id, source, source_message_id
  ) values (
    v_phase, v_date, p_sent_at, p_balance, p_trade_count,
    p_realised_profit, v_trader, 'whatsapp', p_message_id
  )
  on conflict (source, source_message_id) where source_message_id is not null
  do nothing returning id into v_record;

  if v_record is null then
    return 'duplicate';
  end if;
  return 'recorded';
end;
$$;

revoke all on function public.record_whatsapp_trade_report(
  text, text, text, timestamptz, numeric, integer, numeric
) from public, anon, authenticated;
grant execute on function public.record_whatsapp_trade_report(
  text, text, text, timestamptz, numeric, integer, numeric
) to service_role;

create or replace view public.daily_balance_changes
with (security_invoker = true) as
with reports as (
  select b.phase_id, b.trading_date, b.closing_balance, b.trade_count,
         b.realised_profit, p.starting_balance,
         lag(b.trading_date) over phase_dates as previous_report_date,
         lag(b.closing_balance) over phase_dates as previous_closing_balance
  from public.latest_daily_balances b
  join public.phases p on p.id = b.phase_id
  window phase_dates as (partition by b.phase_id order by b.trading_date)
)
select phase_id, trading_date, closing_balance, trade_count, realised_profit,
       previous_report_date, previous_closing_balance,
       closing_balance - coalesce(previous_closing_balance, starting_balance) as balance_change
from reports;

revoke all on public.daily_balance_changes from public, anon;
grant select on public.daily_balance_changes to authenticated, service_role;

commit;
