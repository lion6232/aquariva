-- Make active sessions reusable on client retries and expose scoped status via service role.
create or replace function public.start_aquariva_rewarded_ad_session(p_player_id uuid,p_request_id uuid)
returns jsonb language plpgsql security definer set search_path to 'public','private','pg_temp'
as $function$
declare v_session private.aquariva_rewarded_ad_sessions%rowtype; v_used integer; v_limit integer;
begin
 if p_player_id is null or p_request_id is null then raise exception 'Invalid rewarded ad session'; end if;
 perform 1 from public.player_progress where player_id=p_player_id for update;
 if not found then raise exception 'Player progress not found'; end if;
 update private.aquariva_rewarded_ad_sessions set status='expired' where player_id=p_player_id and status='pending' and expires_at<=now();
 select * into v_session from private.aquariva_rewarded_ad_sessions where player_id=p_player_id and request_id=p_request_id;
 if found then return jsonb_build_object('session_id',v_session.id,'status',v_session.status,'expires_at',v_session.expires_at); end if;
 select * into v_session from private.aquariva_rewarded_ad_sessions where player_id=p_player_id and status='pending' and expires_at>now()
  order by created_at for update limit 1;
 if found then return jsonb_build_object('session_id',v_session.id,'status',v_session.status,'expires_at',v_session.expires_at); end if;
 select rewarded_ads_daily_limit into v_limit from private.aquariva_finance_settings where singleton=true;
 select count(*) into v_used from private.aquariva_rewarded_ad_claims where player_id=p_player_id and claim_type='rewarded_ad' and claim_date=(now() at time zone 'UTC')::date;
 if v_used>=coalesce(v_limit,3) then raise exception 'Daily rewarded hint limit reached'; end if;
 insert into private.aquariva_rewarded_ad_sessions(player_id,request_id) values(p_player_id,p_request_id) returning * into v_session;
 return jsonb_build_object('session_id',v_session.id,'status',v_session.status,'expires_at',v_session.expires_at);
end;
$function$;

create or replace function public.get_aquariva_rewarded_ad_session(p_player_id uuid,p_session_id uuid)
returns jsonb language plpgsql security definer set search_path to 'public','private','pg_temp'
as $function$
declare v_session private.aquariva_rewarded_ad_sessions%rowtype; v_hints integer; v_used integer; v_limit integer;
begin
 select * into v_session from private.aquariva_rewarded_ad_sessions where id=p_session_id and player_id=p_player_id;
 if not found then raise exception 'Rewarded ad session not found'; end if;
 select coalesce(max(quantity),0) into v_hints from public.player_inventory where player_id=p_player_id and item_key='hint';
 select count(*) into v_used from private.aquariva_rewarded_ad_claims where player_id=p_player_id and claim_type='rewarded_ad' and claim_date=(now() at time zone 'UTC')::date;
 select rewarded_ads_daily_limit into v_limit from private.aquariva_finance_settings where singleton=true;
 return jsonb_build_object('session_id',v_session.id,'status',v_session.status,'expires_at',v_session.expires_at,'completed_at',v_session.completed_at,'hints',v_hints,'daily_ad_claims',v_used,'daily_ad_limit',coalesce(v_limit,3));
end;
$function$;
revoke all on function public.get_aquariva_rewarded_ad_session(uuid,uuid) from public,anon,authenticated;
grant execute on function public.get_aquariva_rewarded_ad_session(uuid,uuid) to service_role;
