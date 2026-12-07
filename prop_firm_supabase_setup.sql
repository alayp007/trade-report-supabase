-- Prop Firm Account Management System
-- Supabase / PostgreSQL schema
-- Fresh project only. Run the whole file in Supabase Dashboard > SQL Editor.
-- This is initial setup, not a migration for a database using the earlier schema.
-- MVP assumptions:
--   1) One purchased account normally has one cycle.
--   2) A cycle contains multiple phases (Evaluation 1, Evaluation 2, Funded).
--   3) Every new purchase gets a new Account ID and a new Cycle.
--   4) Balance submissions are append-only; corrections do not erase history.
--   5) Phase changes and breaches are recorded as events and require confirmation.

begin;

create extension if not exists pgcrypto;

-- ---------- ENUMS ----------
do $$ begin
  create type public.account_status as enum
    ('active', 'completed', 'breached', 'expired', 'closed');
exception when duplicate_object then null; end $$;

do $$ begin
  create type public.cycle_status as enum
    ('active', 'completed', 'failed', 'breached', 'expired', 'closed');
exception when duplicate_object then null; end $$;

do $$ begin
  create type public.phase_status as enum
    ('pending', 'active', 'target_reached_pending_confirmation',
     'passed', 'failed', 'breached', 'expired', 'closed');
exception when duplicate_object then null; end $$;

do $$ begin
  create type public.phase_type as enum
    ('evaluation_1', 'evaluation_2', 'evaluation_3', 'funded', 'other');
exception when duplicate_object then null; end $$;

do $$ begin
  create type public.breach_category as enum
    ('daily_drawdown', 'maximum_drawdown', 'consistency',
     'prohibited_strategy', 'hedging', 'news_rule', 'holding_rule',
     'hidden_or_unspecified_rule', 'other');
exception when duplicate_object then null; end $$;

do $$ begin
  create type public.payout_status as enum
    ('requested', 'approved', 'rejected', 'paid', 'cancelled');
exception when duplicate_object then null; end $$;

-- ---------- UPDATED_AT HELPER ----------
create or replace function public.set_updated_at()
returns trigger language plpgsql as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

-- ---------- TRADERS ----------
create table if not exists public.traders (
  id uuid primary key default gen_random_uuid(),
  trader_code text not null unique,             -- TR001, TR002, ...
  display_name text not null,
  whatsapp_number text unique check (whatsapp_number ~ '^\+[1-9][0-9]{1,14}$'),
  auth_user_id uuid unique references auth.users(id) on delete set null,
  is_active boolean not null default true,
  notes text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- ---------- PROP FIRMS ----------
create table if not exists public.prop_firms (
  id uuid primary key default gen_random_uuid(),
  firm_code text not null unique,                -- TF, FN, AU, etc.
  name text not null unique,
  official_website text,
  notes text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- A rule profile describes a particular product/account model at a firm.
create table if not exists public.rule_profiles (
  id uuid primary key default gen_random_uuid(),
  firm_id uuid not null references public.prop_firms(id),
  profile_name text not null,                    -- e.g. 10K 2-Step
  account_size numeric(14,2) not null check (account_size > 0),
  currency_code char(3) not null default 'USD',
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (firm_id, profile_name, account_size, currency_code)
);

-- Each ruleset version is retained. Never overwrite old versions for existing accounts.
create table if not exists public.rule_versions (
  id uuid primary key default gen_random_uuid(),
  rule_profile_id uuid not null references public.rule_profiles(id),
  version_number integer not null check (version_number > 0),
  effective_from date not null,
  effective_to date,
  source_url text,
  verified_by text,
  verified_at timestamptz,
  general_rules jsonb not null default '{}'::jsonb,
  notes text,
  created_at timestamptz not null default now(),
  check (effective_to is null or effective_to >= effective_from),
  unique (rule_profile_id, version_number)
);

-- Phase-specific rules: target, drawdown, minimum days, consistency, etc.
create table if not exists public.phase_rule_configs (
  id uuid primary key default gen_random_uuid(),
  rule_version_id uuid not null references public.rule_versions(id) on delete cascade,
  phase_type public.phase_type not null,
  phase_order integer not null check (phase_order > 0),
  profit_target_pct numeric(8,4),
  daily_drawdown_pct numeric(8,4),
  max_drawdown_pct numeric(8,4),
  min_trading_days integer not null default 0 check (min_trading_days >= 0),
  min_qualifying_profit numeric(14,2) check (min_qualifying_profit >= 0),
  consistency_pct numeric(8,4),
  max_trading_days integer,
  rules_json jsonb not null default '{}'::jsonb,
  notes text,
  unique (rule_version_id, phase_order),
  unique (rule_version_id, phase_type)
);

-- ---------- PURCHASED ACCOUNTS ----------
create table if not exists public.accounts (
  id uuid primary key default gen_random_uuid(),
  account_code text not null unique,             -- TF001, FN001, etc.
  trader_id uuid not null references public.traders(id),
  firm_id uuid not null references public.prop_firms(id),
  rule_profile_id uuid references public.rule_profiles(id),
  rule_version_id uuid references public.rule_versions(id),
  account_size numeric(14,2) not null check (account_size > 0),
  currency_code char(3) not null default 'USD',
  purchase_date date not null default current_date,
  purchase_cost numeric(14,2),
  purchase_cost_currency char(3) default 'USD',
  platform text,
  external_account_reference text,               -- avoid storing passwords/API secrets here
  status public.account_status not null default 'active',
  notes text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- ---------- ACCOUNT CYCLES ----------
-- Normally one cycle per purchased account. A later cycle can be added only
-- for a genuine restart/re-activation of that same purchased account.
create table if not exists public.account_cycles (
  id uuid primary key default gen_random_uuid(),
  account_id uuid not null references public.accounts(id),
  cycle_number integer not null default 1 check (cycle_number > 0),
  status public.cycle_status not null default 'active',
  started_at timestamptz not null default now(),
  ended_at timestamptz,
  end_reason text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (account_id, cycle_number),
  check (ended_at is null or ended_at >= started_at)
);

create unique index if not exists one_active_cycle_per_account
  on public.account_cycles(account_id) where status = 'active';

-- ---------- PHASES ----------
create table if not exists public.phases (
  id uuid primary key default gen_random_uuid(),
  cycle_id uuid not null references public.account_cycles(id),
  phase_code text not null,                       -- P1, P2, FUNDED, etc.
  phase_type public.phase_type not null,
  phase_order integer not null check (phase_order > 0),
  status public.phase_status not null default 'pending',
  starting_balance numeric(14,2) not null check (starting_balance > 0),
  target_balance numeric(14,2),
  rule_config_id uuid references public.phase_rule_configs(id),
  -- Snapshot of applicable rules at phase start, so later firm rule changes
  -- do not rewrite historical account evaluation.
  rules_snapshot jsonb not null default '{}'::jsonb,
  activated_at timestamptz,
  ended_at timestamptz,
  completion_reason text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (cycle_id, phase_order),
  unique (cycle_id, phase_code),
  check (ended_at is null or activated_at is null or ended_at >= activated_at)
);

create unique index if not exists one_active_phase_per_cycle
  on public.phases(cycle_id)
  where status in ('active', 'target_reached_pending_confirmation');

-- ---------- DAILY BALANCE SUBMISSIONS ----------
-- Append-only ledger. Multiple phases can have records on the same date.
-- Multiple submissions for the same phase/date are retained (e.g. corrections);
-- use the latest_daily_balances view for the current reported value.
create table if not exists public.balance_records (
  id uuid primary key default gen_random_uuid(),
  submission_order bigint generated always as identity unique,
  phase_id uuid not null references public.phases(id),
  trading_date date not null,
  submitted_at timestamptz not null default now(),
  closing_balance numeric(14,2) not null check (closing_balance >= 0),
  trade_count integer not null check (trade_count >= 0),
  traded_today boolean generated always as (trade_count > 0) stored,
  realised_profit numeric(14,2),                 -- optional firm-reported daily profit
  submitted_by_trader_id uuid references public.traders(id),
  source text not null default 'manual',          -- whatsapp, dashboard, import
  source_message_id text,
  is_correction boolean not null default false,
  notes text,
  created_at timestamptz not null default now()
);

create index if not exists balance_records_phase_date_idx
  on public.balance_records(phase_id, trading_date, submitted_at desc);

create unique index if not exists balance_source_message_unique
  on public.balance_records(source, source_message_id)
  where source_message_id is not null;

do $$
begin
  alter table public.balance_records
    add constraint whatsapp_message_id_required
    check (source <> 'whatsapp' or nullif(btrim(source_message_id), '') is not null);
exception when duplicate_object then
  null;
end $$;

-- Latest submitted balance for each phase and trading date.
create or replace view public.latest_daily_balances
with (security_invoker = true) as
select distinct on (phase_id, trading_date)
  id, phase_id, trading_date, submitted_at, closing_balance,
  traded_today, trade_count, realised_profit, submitted_by_trader_id, source, is_correction, notes
from public.balance_records
order by phase_id, trading_date, submitted_at desc, submission_order desc;

-- One count per distinct traded date, separately for each phase.
create or replace view public.phase_trading_day_counts
with (security_invoker = true) as
select
  p.id as phase_id,
  count(b.trading_date) filter (where b.traded_today) as trading_days,
  case when rc.id is not null then
    count(b.trading_date) filter (
      where b.traded_today
        and (rc.min_qualifying_profit is null or b.realised_profit >= rc.min_qualifying_profit)
    )
  end as qualifying_days
from public.phases p
left join public.phase_rule_configs rc on rc.id = p.rule_config_id
left join public.latest_daily_balances b on b.phase_id = p.id
group by p.id, rc.id, rc.min_qualifying_profit;

-- ---------- PHASE / ACCOUNT EVENTS ----------
create table if not exists public.phase_events (
  id uuid primary key default gen_random_uuid(),
  cycle_id uuid not null references public.account_cycles(id),
  phase_id uuid references public.phases(id),
  event_type text not null,                       -- target_hit, firm_pass_confirmed,
                                                  -- phase_activated, phase_failed, etc.
  event_at timestamptz not null default now(),
  event_date date not null default current_date,
  details jsonb not null default '{}'::jsonb,
  recorded_by text,                               -- admin, trader, automation, firm
  created_at timestamptz not null default now()
);

-- ---------- BREACH RECORDS ----------
create table if not exists public.breach_records (
  id uuid primary key default gen_random_uuid(),
  cycle_id uuid not null references public.account_cycles(id),
  phase_id uuid references public.phases(id),
  breach_at timestamptz not null default now(),
  breach_date date not null default current_date,
  category public.breach_category not null,
  firm_reason text,
  internal_notes text,
  reported_by_trader_id uuid references public.traders(id),
  reported_by text,
  firm_confirmed boolean not null default false,
  confirmed_at timestamptz,
  evidence_reference text,                        -- storage path / document reference
  created_at timestamptz not null default now()
);

-- ---------- PAYOUTS ----------
create table if not exists public.payout_records (
  id uuid primary key default gen_random_uuid(),
  account_id uuid not null references public.accounts(id),
  cycle_id uuid references public.account_cycles(id),
  phase_id uuid references public.phases(id),
  requested_at timestamptz not null default now(),
  requested_amount numeric(14,2) not null check (requested_amount > 0),
  paid_amount numeric(14,2),
  currency_code char(3) not null default 'USD',
  status public.payout_status not null default 'requested',
  paid_at timestamptz,
  reference_number text,
  notes text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- ---------- UPDATED_AT TRIGGERS ----------
do $$ declare t text; begin
  foreach t in array array[
    'traders','prop_firms','rule_profiles','accounts',
    'account_cycles','phases','payout_records'
  ] loop
    execute format('drop trigger if exists set_updated_at on public.%I', t);
    execute format(
      'create trigger set_updated_at before update on public.%I
       for each row execute function public.set_updated_at()', t
    );
  end loop;
end $$;

-- ---------- DASHBOARD VIEW ----------
create or replace view public.account_overview
with (security_invoker = true) as
select
  a.id as account_id,
  a.account_code,
  t.trader_code,
  t.display_name as trader_name,
  f.name as prop_firm,
  a.account_size,
  a.currency_code,
  a.purchase_date,
  a.purchase_cost,
  a.status as account_status,
  c.id as cycle_id,
  c.cycle_number,
  c.status as cycle_status,
  p.id as active_phase_id,
  p.phase_code as active_phase_code,
  p.phase_type as active_phase_type,
  p.status as active_phase_status,
  p.starting_balance,
  p.target_balance,
  ldb.trading_date as latest_balance_date,
  ldb.closing_balance as latest_closing_balance,
  coalesce(tdc.trading_days, 0) as active_phase_trading_days,
  tdc.qualifying_days as active_phase_qualifying_days,
  ldb.trade_count as latest_trade_count
from public.accounts a
join public.traders t on t.id = a.trader_id
join public.prop_firms f on f.id = a.firm_id
left join public.account_cycles c
  on c.account_id = a.id and c.status = 'active'
left join public.phases p
  on p.cycle_id = c.id
  and p.status in ('active', 'target_reached_pending_confirmation')
left join lateral (
  select x.trading_date, x.closing_balance, x.trade_count
  from public.latest_daily_balances x
  where x.phase_id = p.id
  order by x.trading_date desc
  limit 1
) ldb on true
left join public.phase_trading_day_counts tdc on tdc.phase_id = p.id;

-- ---------- ROW LEVEL SECURITY ----------
-- By default, browser/API users get no access unless their JWT app_metadata
-- contains role=admin. n8n should use the Supabase service-role key stored
-- securely in n8n credentials (never in a browser or WhatsApp message).
-- You can add trader-specific policies later if traders will log into a portal.
do $$ declare t text; begin
  foreach t in array array[
    'traders','prop_firms','rule_profiles','rule_versions',
    'phase_rule_configs','accounts','account_cycles','phases',
    'balance_records','phase_events','breach_records','payout_records'
  ] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('drop policy if exists admin_all on public.%I', t);
    execute format(
      'create policy admin_all on public.%I
       for all to authenticated
       using ((auth.jwt() -> ''app_metadata'' ->> ''role'') = ''admin'')
       with check ((auth.jwt() -> ''app_metadata'' ->> ''role'') = ''admin'')', t
    );
  end loop;
end $$;

-- No anonymous API access to the reporting layer.
revoke all on public.latest_daily_balances, public.phase_trading_day_counts,
  public.account_overview from public, anon;
grant select on public.latest_daily_balances, public.phase_trading_day_counts,
  public.account_overview to authenticated, service_role;

-- ---------- STARTER DATA ----------
-- Insert your 10 traders by replacing names and WhatsApp numbers.
-- Example:
-- insert into public.traders (trader_code, display_name, whatsapp_number)
-- values ('TR001', 'Trader 1', '+91XXXXXXXXXX');

-- Create firms and rule profiles only after verifying the firm's current rules.
-- Do not guess or hardcode undocumented rules. Store source_url and verified_at.

commit;
