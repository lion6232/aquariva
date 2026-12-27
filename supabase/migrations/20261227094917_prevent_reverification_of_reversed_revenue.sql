-- A reversed provider revenue event is terminal. Re-verification would otherwise
-- leave the gift reserve debited because the original credit is idempotent.
create or replace function private.guard_aquariva_verified_revenue_event()
returns trigger
language plpgsql
set search_path to 'pg_catalog', 'private'
as $function$
begin
  if tg_op = 'UPDATE' then
    if old.event_status = 'reversed' and new.event_status <> 'reversed' then
      raise exception 'Reversed revenue events are terminal and cannot be re-verified';
    end if;
    if old.event_status = 'verified' then
      if new.event_status not in ('verified', 'reversed') then
        raise exception 'Verified revenue events may only remain verified or be reversed';
      end if;
      if new.amount_usd is distinct from old.amount_usd
         or new.provider_event_id is distinct from old.provider_event_id
         or new.provider is distinct from old.provider
         or new.currency is distinct from old.currency
         or new.player_id is distinct from old.player_id then
        raise exception 'Verified revenue event financial fields are immutable';
      end if;
    end if;
  end if;
  if new.event_status = 'verified' and new.verified_at is null then
    new.verified_at := now();
  end if;
  return new;
end;
$function$;
