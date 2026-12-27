-- Guard financial fields once an ad revenue event is verified.
create or replace function private.guard_aquariva_verified_revenue_event()
returns trigger
language plpgsql
set search_path to 'pg_catalog', 'private'
as $function$
begin
  if tg_op = 'UPDATE' and old.event_status = 'verified' then
    if new.amount_usd is distinct from old.amount_usd
       or new.provider_event_id is distinct from old.provider_event_id
       or new.provider is distinct from old.provider
       or new.currency is distinct from old.currency then
      raise exception 'Verified revenue event financial fields are immutable';
    end if;
  end if;
  if new.event_status = 'verified' and new.verified_at is null then
    new.verified_at := now();
  end if;
  return new;
end;
$function$;

drop trigger if exists trg_guard_aquariva_verified_revenue_event on private.aquariva_ad_revenue_events;
create trigger trg_guard_aquariva_verified_revenue_event
before insert or update on private.aquariva_ad_revenue_events
for each row execute function private.guard_aquariva_verified_revenue_event();
