alter table public.player_progress
 add column if not exists next_chest_level integer not null default 4,
 add column if not exists chest_drop_count integer not null default 0;
alter table public.player_progress
 add constraint player_progress_next_chest_level_check check (next_chest_level between 1 and 10000),
 add constraint player_progress_chest_drop_count_check check (chest_drop_count >= 0);

create or replace function public.award_aquariva_chest_drop(p_player_id uuid,p_completed_level integer)
returns jsonb language plpgsql set search_path to 'public','pg_temp' as $$
declare v_next integer; v_count integer; v_type text; v_id uuid; v_delay integer;
begin
 select next_chest_level,chest_drop_count into v_next,v_count
 from public.player_progress where player_id=p_player_id for update;
 if not found then raise exception 'Player progress not found'; end if;
 if p_completed_level is null or p_completed_level<1 or p_completed_level>10000 then raise exception 'Invalid completed level'; end if;
 if p_completed_level<v_next then return null; end if;
 v_count:=v_count+1;
 if v_count=1 then v_type:='normal';
 else
  if random()<0.70 then v_type:='normal';
  elsif random()<0.8333333333 then v_type:='mythic';
  else v_type:='legendary'; end if;
 end if;
 insert into public.aquariva_chests(player_id,chest_type) values(p_player_id,v_type) returning id into v_id;
 v_delay:=6+floor(random()*7)::integer;
 update public.player_progress set chest_drop_count=v_count,next_chest_level=least(10000,p_completed_level+v_delay),updated_at=now() where player_id=p_player_id;
 return jsonb_build_object('id',v_id,'chest_type',v_type,'next_chest_level',least(10000,p_completed_level+v_delay));
end; $$;
revoke all on function public.award_aquariva_chest_drop(uuid,integer) from public,anon,authenticated;
grant execute on function public.award_aquariva_chest_drop(uuid,integer) to service_role;
