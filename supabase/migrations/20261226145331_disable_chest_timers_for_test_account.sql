create or replace function public.start_aquariva_chest(p_player_id uuid, p_chest_id uuid)
returns jsonb
language plpgsql
set search_path to 'public', 'pg_temp'
as $function$
declare
  v_chest public.aquariva_chests%rowtype;
  v_hours integer;
  v_no_timer boolean := false;
begin
  perform 1 from public.player_progress where player_id=p_player_id for update;
  if not found then raise exception 'Player progress not found'; end if;
  select * into v_chest from public.aquariva_chests
    where id=p_chest_id and player_id=p_player_id for update;
  if not found or v_chest.status <> 'stored' then raise exception 'Chest is not available'; end if;
  if exists(select 1 from public.aquariva_chests where player_id=p_player_id and status='opening') then
    raise exception 'Another chest is already opening';
  end if;
  select exists(select 1 from public.players where id=p_player_id and telegram_id=5528583899)
    into v_no_timer;
  v_hours := case when v_no_timer then 0
                  when v_chest.chest_type in ('normal','wood') then 1
                  when v_chest.chest_type='mythic' then 6 else 12 end;
  update public.aquariva_chests
    set status='opening',opened_at=now(),ready_at=now()+make_interval(hours=>v_hours)
    where id=p_chest_id;
  return jsonb_build_object('id',p_chest_id,'chest_type',v_chest.chest_type,
    'status','opening','ready_at',now()+make_interval(hours=>v_hours));
end;
$function$;
update public.aquariva_chests c
set ready_at=now()
from public.players p
where c.player_id=p.id
  and p.telegram_id=5528583899
  and c.status='opening'
  and c.ready_at > now();
