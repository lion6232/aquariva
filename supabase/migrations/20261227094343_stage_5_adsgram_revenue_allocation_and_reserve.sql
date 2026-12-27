-- Stage 5: allocate verified AdsGram revenue and maintain the gift reserve.
create or replace function private.apply_aquariva_revenue_allocation()
returns trigger
language plpgsql
set search_path to 'pg_catalog', 'private'
as $function$
declare
  v_settings private.aquariva_finance_settings%rowtype;
  v_gifts numeric(14,6);
  v_infrastructure numeric(14,6);
  v_acquisition numeric(14,6);
  v_owner_profit numeric(14,6);
  v_gift_allocated numeric(14,6);
begin
  if new.event_status = 'verified'
     and (tg_op = 'INSERT' or old.event_status is distinct from 'verified') then
    select * into strict v_settings
      from private.aquariva_finance_settings where singleton = true;
    v_gifts := round(new.amount_usd * v_settings.gifts_share_pct / 100, 6);
    v_infrastructure := round(new.amount_usd * v_settings.infrastructure_share_pct / 100, 6);
    v_acquisition := round(new.amount_usd * v_settings.acquisition_share_pct / 100, 6);
    v_owner_profit := new.amount_usd - v_gifts - v_infrastructure - v_acquisition;
    insert into private.aquariva_revenue_allocations
      (revenue_event_id, bucket, share_pct, amount_usd)
    values
      (new.id, 'gifts', v_settings.gifts_share_pct, v_gifts),
      (new.id, 'infrastructure', v_settings.infrastructure_share_pct, v_infrastructure),
      (new.id, 'acquisition', v_settings.acquisition_share_pct, v_acquisition),
      (new.id, 'owner_profit', v_settings.owner_profit_share_pct, v_owner_profit)
    on conflict (revenue_event_id, bucket) do nothing;
    insert into private.aquariva_gift_reserve_ledger
      (direction, amount_usd, reason, reference_key, metadata)
    values
      ('credit', v_gifts, 'ad_revenue_allocation', 'adsgram_revenue:' || new.id::text,
       jsonb_build_object('revenue_event_id', new.id, 'provider_event_id', new.provider_event_id))
    on conflict (reference_key) do nothing;
  elsif tg_op = 'UPDATE'
        and old.event_status = 'verified'
        and new.event_status = 'reversed' then
    select coalesce(sum(amount_usd), 0) into v_gift_allocated
      from private.aquariva_revenue_allocations
     where revenue_event_id = new.id and bucket = 'gifts';
    if v_gift_allocated > 0 then
      insert into private.aquariva_gift_reserve_ledger
        (direction, amount_usd, reason, reference_key, metadata)
      values
        ('debit', v_gift_allocated, 'manual_adjustment',
         'adsgram_reversal:' || new.id::text,
         jsonb_build_object('revenue_event_id', new.id, 'provider_event_id', new.provider_event_id,
                            'reversal_reason', 'verified_ad_revenue_reversed'))
      on conflict (reference_key) do nothing;
    end if;
  end if;
  return new;
end;
$function$;

drop trigger if exists trg_apply_aquariva_revenue_allocation on private.aquariva_ad_revenue_events;
create trigger trg_apply_aquariva_revenue_allocation
after insert or update of event_status on private.aquariva_ad_revenue_events
for each row execute function private.apply_aquariva_revenue_allocation();

create or replace view private.aquariva_revenue_allocation_summary
with (security_invoker = true)
as
select a.bucket, sum(a.amount_usd)::numeric(14,6) as allocated_usd,
       count(distinct a.revenue_event_id) as revenue_events
from private.aquariva_revenue_allocations a
join private.aquariva_ad_revenue_events e on e.id = a.revenue_event_id
where e.event_status = 'verified'
group by a.bucket;
