alter table private.aquariva_rewarded_ad_sessions add column if not exists consumed_at timestamptz;
create or replace function public.consume_aquariva_rewarded_tool(p_player_id uuid,p_session_id uuid,p_reward_key text) returns jsonb language plpgsql security definer set search_path to 'public','private','pg_temp' as $function$
declare v_session private.aquariva_rewarded_ad_sessions%rowtype; v_remaining integer;
begin
 if p_reward_key not in ('hint','extra_tube','small_tube','mix','undo') then raise exception 'Invalid rewarded game tool'; end if;
 perform 1 from public.player_progress where player_id=p_player_id for update;
 if not found then raise exception 'Player progress not found'; end if;
 select * into v_session from private.aquariva_rewarded_ad_sessions where id=p_session_id and player_id=p_player_id for update;
 if not found or v_session.status<>'completed' or v_session.reward_key<>p_reward_key or v_session.consumed_at is not null then raise exception 'Rewarded tool grant is invalid or already used'; end if;
 if p_reward_key='extra_tube' then
  if exists(select 1 from public.player_inventory where player_id=p_player_id and item_key='active_extra_tube' and quantity>0) then raise exception 'Extra tube is already active'; end if;
  update public.player_inventory set quantity=quantity-1,updated_at=now() where player_id=p_player_id and item_key='extra_tube' and quantity>0 returning quantity into v_remaining;
  if v_remaining is null then raise exception 'Rewarded extra tube is missing'; end if;
  insert into public.player_inventory(player_id,item_key,quantity,updated_at) values(p_player_id,'active_extra_tube',1,now()) on conflict(player_id,item_key) do update set quantity=1,updated_at=now();
 else
  update public.player_inventory set quantity=quantity-1,updated_at=now() where player_id=p_player_id and item_key=p_reward_key and quantity>0 returning quantity into v_remaining;
  if v_remaining is null then raise exception 'Rewarded game tool is missing'; end if;
 end if;
 update private.aquariva_rewarded_ad_sessions set consumed_at=now() where id=v_session.id and consumed_at is null;
 if not found then raise exception 'Rewarded tool grant was already used'; end if;
 return jsonb_build_object('ok',true,'reward_key',p_reward_key,'inventory',public.get_aquariva_inventory(p_player_id));
end; $function$;
revoke all on function public.consume_aquariva_rewarded_tool(uuid,uuid,text) from public,anon,authenticated;
grant execute on function public.consume_aquariva_rewarded_tool(uuid,uuid,text) to service_role;
