create table if not exists private.aquariva_vip_tool_claims (player_id uuid not null references public.players(id) on delete cascade,request_id uuid not null,reward_key text not null check(reward_key in ('hint','extra_tube','small_tube','mix','undo')),created_at timestamptz not null default now(),primary key(player_id,request_id));
alter table private.aquariva_vip_tool_claims enable row level security;
revoke all on table private.aquariva_vip_tool_claims from public,anon,authenticated;
create or replace function public.claim_aquariva_vip_tool(p_player_id uuid,p_reward_key text,p_request_id uuid) returns jsonb language plpgsql security definer set search_path=public,private,pg_temp as $function$
declare v_expires timestamptz;v_inserted uuid;
begin
 if p_player_id is null or p_request_id is null or p_reward_key not in ('hint','extra_tube','small_tube','mix','undo') then raise exception 'Invalid VIP reward request';end if;
 select vip_expires_at into v_expires from public.players where id=p_player_id for update;
 if not found then raise exception 'Player not found';end if;
 if v_expires is null or v_expires<=now() then raise exception 'Active VIP subscription required';end if;
 if p_reward_key='extra_tube' and exists(select 1 from public.player_inventory where player_id=p_player_id and item_key='active_extra_tube' and quantity>0) then raise exception 'Extra tube is already active';end if;
 insert into private.aquariva_vip_tool_claims(player_id,request_id,reward_key) values(p_player_id,p_request_id,p_reward_key) on conflict(player_id,request_id) do nothing returning request_id into v_inserted;
 if v_inserted is not null and p_reward_key='extra_tube' then
  insert into public.player_inventory(player_id,item_key,quantity,updated_at) values(p_player_id,'active_extra_tube',1,now()) on conflict(player_id,item_key) do update set quantity=1,updated_at=now();
 end if;
 return jsonb_build_object('ok',true,'granted',v_inserted is not null,'duplicate',v_inserted is null,'reward_key',p_reward_key,'inventory',public.get_aquariva_inventory(p_player_id));
end;$function$;
revoke all on function public.claim_aquariva_vip_tool(uuid,text,uuid) from public,anon,authenticated;
grant execute on function public.claim_aquariva_vip_tool(uuid,text,uuid) to service_role;
create or replace function public.start_aquariva_chest(p_player_id uuid,p_chest_id uuid) returns jsonb language plpgsql set search_path=public,pg_temp as $function$
declare v_chest public.aquariva_chests%rowtype;v_base_minutes integer;v_minutes integer;v_no_timer boolean:=false;v_is_vip boolean:=false;v_ready_at timestamptz;
begin
 perform 1 from public.player_progress where player_id=p_player_id for update;if not found then raise exception 'Player progress not found';end if;
 select * into v_chest from public.aquariva_chests where id=p_chest_id and player_id=p_player_id for update;
 if not found or v_chest.status<>'stored' then raise exception 'Chest is not available';end if;
 if exists(select 1 from public.aquariva_chests where player_id=p_player_id and status='opening') then raise exception 'Another chest is already opening';end if;
 select coalesce(bool_or(telegram_id=5528583899),false),coalesce(bool_or(vip_expires_at>now()),false) into v_no_timer,v_is_vip from public.players where id=p_player_id;
 v_base_minutes:=case when v_chest.chest_type in ('normal','wood') then 60 when v_chest.chest_type='mythic' then 360 else 720 end;
 if v_no_timer then v_minutes:=0;elsif v_is_vip then v_minutes:=v_base_minutes/2;else v_minutes:=v_base_minutes;end if;
 v_ready_at:=now()+make_interval(mins=>v_minutes);
 update public.aquariva_chests set status='opening',opened_at=now(),ready_at=v_ready_at where id=p_chest_id;
 return jsonb_build_object('id',p_chest_id,'chest_type',v_chest.chest_type,'status','opening','ready_at',v_ready_at,'vip_speedup',v_is_vip and not v_no_timer,'wait_minutes',v_minutes);
end;$function$;