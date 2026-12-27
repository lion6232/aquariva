-- AquaRiva financial foundation.
-- This migration is additive: it does not modify player balances or existing game tables.

create schema if not exists private;
revoke all on schema private from public, anon, authenticated;
grant usage on schema private to service_role;

create table if not exists private.aquariva_finance_settings (
  singleton boolean primary key default true check (singleton),
  ads_provider text not null default 'adsgram' check (ads_provider = 'adsgram'),
  ads_model text not null default 'balanced' check (ads_model = 'balanced'),
  payout_threshold_aqua_stars integer not null default 50 check (payout_threshold_aqua_stars >= 50),
  aqua_star_usd_value numeric(12,6) not null default 0.020000 check (aqua_star_usd_value > 0),
  gifts_share_pct numeric(5,2) not null default 35.00 check (gifts_share_pct between 0 and 100),
  infrastructure_share_pct numeric(5,2) not null default 15.00 check (infrastructure_share_pct between 0 and 100),
  acquisition_share_pct numeric(5,2) not null default 10.00 check (acquisition_share_pct between 0 and 100),
  owner_profit_share_pct numeric(5,2) not null default 40.00 check (owner_profit_share_pct between 0 and 100),
  reserve_coverage_target numeric(6,3) not null default 1.250 check (reserve_coverage_target >= 1),
  rewarded_ads_daily_limit integer not null default 3 check (rewarded_ads_daily_limit between 0 and 20),
  hints_per_verified_ad integer not null default 1 check (hints_per_verified_ad between 1 and 5),
  free_daily_hints integer not null default 1 check (free_daily_hints between 0 and 10),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint aquariva_finance_shares_total check (
    gifts_share_pct + infrastructure_share_pct + acquisition_share_pct + owner_profit_share_pct = 100
  )
);

insert into private.aquariva_finance_settings(singleton)
values (true)
on conflict (singleton) do nothing;

create table if not exists private.aquariva_ad_revenue_events (
  id uuid primary key default gen_random_uuid(),
  provider text not null default 'adsgram' check (provider = 'adsgram'),
  provider_event_id text not null,
  player_id uuid references public.players(id) on delete set null,
  amount_usd numeric(14,6) not null check (amount_usd >= 0),
  currency char(3) not null default 'USD' check (currency = 'USD'),
  event_status text not null default 'received'
    check (event_status in ('received','verified','rejected','reversed')),
  provider_event_at timestamptz,
  received_at timestamptz not null default now(),
  verified_at timestamptz,
  metadata jsonb not null default '{}'::jsonb,
  unique(provider, provider_event_id)
);

create index if not exists aquariva_ad_revenue_status_received_idx
  on private.aquariva_ad_revenue_events(event_status, received_at desc);
create index if not exists aquariva_ad_revenue_player_received_idx
  on private.aquariva_ad_revenue_events(player_id, received_at desc);

create table if not exists private.aquariva_revenue_allocations (
  id uuid primary key default gen_random_uuid(),
  revenue_event_id uuid not null references private.aquariva_ad_revenue_events(id) on delete restrict,
  bucket text not null check (bucket in ('gifts','infrastructure','acquisition','owner_profit')),
  share_pct numeric(5,2) not null check (share_pct between 0 and 100),
  amount_usd numeric(14,6) not null check (amount_usd >= 0),
  created_at timestamptz not null default now(),
  unique(revenue_event_id, bucket)
);

create table if not exists private.aquariva_gift_reserve_ledger (
  id uuid primary key default gen_random_uuid(),
  direction text not null check (direction in ('credit','debit')),
  amount_usd numeric(14,6) not null check (amount_usd > 0),
  reason text not null check (reason in ('ad_revenue_allocation','gift_purchase','gift_refund','manual_adjustment')),
  reference_key text not null unique,
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists aquariva_gift_reserve_created_idx
  on private.aquariva_gift_reserve_ledger(created_at desc);

create table if not exists private.aquariva_aqua_star_liability_ledger (
  id uuid primary key default gen_random_uuid(),
  source_star_ledger_id uuid not null unique
    references public.star_ledger(id) on delete restrict,
  player_id uuid not null references public.players(id) on delete restrict,
  amount_aqua_stars integer not null check (amount_aqua_stars <> 0),
  unit_value_usd numeric(12,6) not null check (unit_value_usd > 0),
  created_at timestamptz not null default now()
);
create index if not exists aquariva_star_liability_player_idx
  on private.aquariva_aqua_star_liability_ledger(player_id, created_at desc);

create or replace function private.sync_aquariva_star_liability()
returns trigger
language plpgsql
security invoker
set search_path = pg_catalog, private
as $$
declare
  v_unit_value numeric(12,6);
begin
  select aqua_star_usd_value
    into v_unit_value
    from private.aquariva_finance_settings
   where singleton = true;

  insert into private.aquariva_aqua_star_liability_ledger
    (source_star_ledger_id, player_id, amount_aqua_stars, unit_value_usd)
  values
    (new.id, new.player_id, new.amount, coalesce(v_unit_value, 0.020000))
  on conflict (source_star_ledger_id) do nothing;

  return new;
end;
$$;

revoke all on function private.sync_aquariva_star_liability() from public, anon, authenticated;
grant execute on function private.sync_aquariva_star_liability() to service_role;

drop trigger if exists trg_sync_aquariva_star_liability on public.star_ledger;
create trigger trg_sync_aquariva_star_liability
after insert on public.star_ledger
for each row execute function private.sync_aquariva_star_liability();

insert into private.aquariva_aqua_star_liability_ledger
  (source_star_ledger_id, player_id, amount_aqua_stars, unit_value_usd)
select l.id, l.player_id, l.amount, s.aqua_star_usd_value
  from public.star_ledger l
 cross join private.aquariva_finance_settings s
 where s.singleton = true
on conflict (source_star_ledger_id) do nothing;

create or replace view private.aquariva_financial_summary
with (security_invoker = true)
as
select
  coalesce((select sum(amount_usd) from private.aquariva_ad_revenue_events where event_status = 'verified'), 0)::numeric(14,6)
    as verified_ad_revenue_usd,
  coalesce((select sum(case when direction = 'credit' then amount_usd else -amount_usd end)
              from private.aquariva_gift_reserve_ledger), 0)::numeric(14,6)
    as gift_reserve_usd,
  coalesce((select sum(stars_balance) from public.player_progress), 0)::bigint
    as outstanding_aqua_stars,
  (coalesce((select sum(stars_balance) from public.player_progress), 0) *
    (select aqua_star_usd_value from private.aquariva_finance_settings where singleton = true))::numeric(14,6)
    as outstanding_gift_liability_usd,
  case
    when coalesce((select sum(stars_balance) from public.player_progress), 0) <= 0 then null
    else (
      coalesce((select sum(case when direction = 'credit' then amount_usd else -amount_usd end)
                  from private.aquariva_gift_reserve_ledger), 0) /
      (coalesce((select sum(stars_balance) from public.player_progress), 0) *
       (select aqua_star_usd_value from private.aquariva_finance_settings where singleton = true))
    )::numeric(14,6)
  end as gift_reserve_coverage_ratio;

alter view private.aquariva_financial_summary set (security_invoker = true);

alter table private.aquariva_finance_settings enable row level security;
alter table private.aquariva_finance_settings force row level security;
alter table private.aquariva_ad_revenue_events enable row level security;
alter table private.aquariva_ad_revenue_events force row level security;
alter table private.aquariva_revenue_allocations enable row level security;
alter table private.aquariva_revenue_allocations force row level security;
alter table private.aquariva_gift_reserve_ledger enable row level security;
alter table private.aquariva_gift_reserve_ledger force row level security;
alter table private.aquariva_aqua_star_liability_ledger enable row level security;
alter table private.aquariva_aqua_star_liability_ledger force row level security;

revoke all on all tables in schema private from public, anon, authenticated;
grant select, insert, update on private.aquariva_finance_settings to service_role;
grant select, insert, update on private.aquariva_ad_revenue_events to service_role;
grant select, insert, update on private.aquariva_revenue_allocations to service_role;
grant select, insert on private.aquariva_gift_reserve_ledger to service_role;
grant select, insert on private.aquariva_aqua_star_liability_ledger to service_role;
grant select on private.aquariva_financial_summary to service_role;
