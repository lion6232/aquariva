alter table private.aquariva_rewarded_ad_sessions add column if not exists reward_key text not null default 'hint';
alter table private.aquariva_rewarded_ad_sessions drop constraint if exists aquariva_rewarded_ad_sessions_reward_key_check;
alter table private.aquariva_rewarded_ad_sessions add constraint aquariva_rewarded_ad_sessions_reward_key_check check (reward_key in ('hint','extra_tube','small_tube','mix','undo'));
alter table public.player_inventory drop constraint if exists player_inventory_item_key_check;
alter table public.player_inventory add constraint player_inventory_item_key_check check (item_key = any(array['hint','extra_tube','active_extra_tube','small_tube','mix','undo']::text[]) or item_key ~ '^cosmetic_[a-z0-9_]{1,48}$');
create or replace function public.get_aquariva_inventory(p_player_id uuid) returns jsonb language plpgsql set search_path to 'public','pg_temp' as $function$
declare hint_count integer; extra_count integer; active_count integer; small_count integer; mix_count integer; undo_count integer; balance bigint;
begin
 select aqua_coins into balance from public.player_progress where player_id=p_player_id;
 if not found then raise exception 'Player progress not found'; end if;
 select coalesce(max(quantity) filter(where item_key='hint'),0),coalesce(max(quantity) filter(where item_key='extra_tube'),0),coalesce(max(quantity) filter(where item_key='active_extra_tube'),0),coalesce(max(quantity) filter(where item_key='small_tube'),0),coalesce(max(quantity) filter(where item_key='mix'),0),coalesce(max(quantity) filter(where item_key='undo'),0)
 into hint_count,extra_count,active_count,small_count,mix_count,undo_count from public.player_inventory where player_id=p_player_id;
 return jsonb_build_object('hints',hint_count,'extra_tubes',extra_count,'active_extra_tubes',active_count,'small_tubes',small_count,'mixes',mix_count,'undos',undo_count,'aqua_coins',balance);
end; $function$;
create or replace function public.start_aquariva_rewarded_ad_session(p_player_id uuid,p_request_id uuid,p_reward_key text) returns jsonb language plpgsql security definer set search_path to 'public','private','pg_temp' as $function$
declare v_session private.aquariva_rewarded_ad_sessions%rowtype;
begin
 if p_player_id is null or p_request_id is null or p_reward_key not in ('hint','extra_tube','small_tube','mix','undo') then raise exception 'Invalid rewarded ad session'; end if;
 perform 1 from public.player_progress where player_id=p_player_id for update;
 if not found then raise exception 'Player progress not found'; end if;
 update private.aquariva_rewarded_ad_sessions set status='expired' where player_id=p_player_id and status='pending' and expires_at<=now();
 select * into v_session from private.aquariva_rewarded_ad_sessions where player_id=p_player_id and request_id=p_request_id;
 if found then
  if v_session.reward_key<>p_reward_key then raise exception 'Rewarded ad request mismatch'; end if;
  return jsonb_build_object('session_id',v_session.id,'status',v_session.status,'expires_at',v_session.expires_at,'reward_key',v_session.reward_key);
 end if;
 select * into v_session from private.aquariva_rewarded_ad_sessions where player_id=p_player_id and status='pending' and expires_at>now() order by created_at for update limit 1;
 if found then
  if v_session.reward_key<>p_reward_key then raise exception 'Another rewarded action is already awaiting confirmation'; end if;
  return jsonb_build_object('session_id',v_session.id,'status',v_session.status,'expires_at',v_session.expires_at,'reward_key',v_session.reward_key);
 end if;
 insert into private.aquariva_rewarded_ad_sessions(player_id,request_id,reward_key) values(p_player_id,p_request_id,p_reward_key) returning * into v_session;
 return jsonb_build_object('session_id',v_session.id,'status',v_session.status,'expires_at',v_session.expires_at,'reward_key',v_session.reward_key);
end; $function$;
create or replace function public.complete_aquariva_rewarded_ad_session(p_telegram_id bigint) returns jsonb language plpgsql security definer set search_path to 'public','private','pg_temp' as $function$
declare v_player_id uuid; v_session private.aquariva_rewarded_ad_sessions%rowtype; v_quantity integer;
begin
 if p_telegram_id is null or p_telegram_id<=0 then raise exception 'Invalid Telegram user'; end if;
 select id into v_player_id from public.players where telegram_id=p_telegram_id;
 if v_player_id is null then raise exception 'Player not found'; end if;
 perform 1 from public.player_progress where player_id=v_player_id for update;
 select * into v_session from private.aquariva_rewarded_ad_sessions where player_id=v_player_id and status='pending' and expires_at>now() order by created_at for update limit 1;
 if not found then return jsonb_build_object('granted',false,'reason','no_pending_session'); end if;
 update private.aquariva_rewarded_ad_sessions set status='completed',completed_at=now() where id=v_session.id;
 insert into private.aquariva_rewarded_ad_claims(player_id,claim_type,request_id,block_id) values(v_player_id,'rewarded_ad',v_session.request_id,'68114') on conflict(player_id,request_id) do nothing;
 if not found then return jsonb_build_object('granted',false,'reason','duplicate'); end if;
 insert into public.player_inventory(player_id,item_key,quantity,updated_at) values(v_player_id,v_session.reward_key,1,now())
 on conflict(player_id,item_key) do update set quantity=public.player_inventory.quantity+1,updated_at=now();
 select quantity into v_quantity from public.player_inventory where player_id=v_player_id and item_key=v_session.reward_key;
 return jsonb_build_object('granted',true,'reward_key',v_session.reward_key,'quantity',v_quantity,'session_id',v_session.id);
end; $function$;
create or replace function public.get_aquariva_rewarded_ad_session(p_player_id uuid,p_session_id uuid) returns jsonb language plpgsql security definer set search_path to 'public','private','pg_temp' as $function$
declare v_session private.aquariva_rewarded_ad_sessions%rowtype; v_hints integer; v_used integer; v_limit integer;
begin
 select * into v_session from private.aquariva_rewarded_ad_sessions where id=p_session_id and player_id=p_player_id;
 if not found then raise exception 'Rewarded ad session not found'; end if;
 select coalesce(max(quantity),0) into v_hints from public.player_inventory where player_id=p_player_id and item_key='hint';
 select count(*) into v_used from private.aquariva_rewarded_ad_claims where player_id=p_player_id and claim_type='rewarded_ad' and claim_date=(now() at time zone 'UTC')::date;
 select rewarded_ads_daily_limit into v_limit from private.aquariva_finance_settings where singleton=true;
 return jsonb_build_object('session_id',v_session.id,'status',v_session.status,'expires_at',v_session.expires_at,'completed_at',v_session.completed_at,'reward_key',v_session.reward_key,'hints',v_hints,'daily_ad_claims',v_used,'daily_ad_limit',null);
end; $function$;
create or replace function public.consume_aquariva_game_tool(p_player_id uuid,p_item_key text) returns jsonb language plpgsql security definer set search_path to 'public','private','pg_temp' as $function$
declare v_remaining integer;
begin
 if p_item_key not in ('mix','undo') then raise exception 'Invalid game tool'; end if;
 perform 1 from public.player_progress where player_id=p_player_id for update;
 if not found then raise exception 'Player progress not found'; end if;
 update public.player_inventory set quantity=quantity-1,updated_at=now() where player_id=p_player_id and item_key=p_item_key and quantity>0 returning quantity into v_remaining;
 if v_remaining is null then raise exception 'No rewarded game tool available'; end if;
 return jsonb_build_object('item_key',p_item_key,'quantity',v_remaining);
end; $function$;
revoke all on function public.start_aquariva_rewarded_ad_session(uuid,uuid,text) from public,anon,authenticated;
grant execute on function public.start_aquariva_rewarded_ad_session(uuid,uuid,text) to service_role;
revoke all on function public.complete_aquariva_rewarded_ad_session(bigint) from public,anon,authenticated;
grant execute on function public.complete_aquariva_rewarded_ad_session(bigint) to service_role;
revoke all on function public.get_aquariva_rewarded_ad_session(uuid,uuid) from public,anon,authenticated;
grant execute on function public.get_aquariva_rewarded_ad_session(uuid,uuid) to service_role;
revoke all on function public.consume_aquariva_game_tool(uuid,text) from public,anon,authenticated;
grant execute on function public.consume_aquariva_game_tool(uuid,text) to service_role;
