-- Guarantee exactly 4 Aqua Stars in each player's first successfully stored chest.
-- The marker lives on player_progress and is intentionally not cleared by game resets.

alter table public.player_progress
  add column if not exists first_chest_stars_awarded boolean not null default false;

-- Preserve the historical first-chest state for players who already received a chest.
update public.player_progress p
   set first_chest_stars_awarded = true
 where p.first_chest_stars_awarded = false
   and exists (
     select 1
       from public.aquariva_chests c
      where c.player_id = p.player_id
        and c.status <> 'burned'
   );

create or replace function public.ensure_first_aquariva_chest_stars()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $function$
begin
  if new.status <> 'burned' then
    update public.player_progress
       set first_chest_stars_awarded = true
     where player_id = new.player_id
       and first_chest_stars_awarded = false;

    if found then
      new.reward_stars := 4;
    end if;
  end if;

  return new;
end;
$function$;

drop trigger if exists aquariva_first_chest_four_stars on public.aquariva_chests;
create trigger aquariva_first_chest_four_stars
before insert on public.aquariva_chests
for each row
execute function public.ensure_first_aquariva_chest_stars();

revoke all on function public.ensure_first_aquariva_chest_stars() from public, anon, authenticated;
