-- Server-side AdsGram Reward URL sessions. A client-side SDK callback alone is not trusted.
create table if not exists private.aquariva_rewarded_ad_sessions (
 id uuid primary key default gen_random_uuid(),
 player_id uuid not null references public.players(id) on delete cascade,
 request_id uuid not null,
 status text not null default 'pending' check (status in ('pending','completed','expired')),
 created_at timestamptz not null default now(),
 expires_at timestamptz not null default (now()+interval '10 minutes'),
 completed_at timestamptz,
 unique(player_id,request_id)
);
create unique index if not exists aquariva_rewarded_ad_one_pending_per_player
 on private.aquariva_rewarded_ad_sessions(player_id) where status='pending';
create index if not exists aquariva_rewarded_ad_sessions_expiry_idx
 on private.aquariva_rewarded_ad_sessions(expires_at) where status='pending';
alter table private.aquariva_rewarded_ad_sessions enable row level security;
alter table private.aquariva_rewarded_ad_sessions force row level security;
revoke all on private.aquariva_rewarded_ad_sessions from public,anon,authenticated;
grant select,insert,update on private.aquariva_rewarded_ad_sessions to service_role;

create or replace function public.start_aquariva_rewarded_ad_session(p_player_id uuid,p_request_id uuid)
returns jsonb language plpgsql security definer set search_path to 'public','private','pg_temp'
as $function$
declare v_session private.aquariva_rewarded_ad_sessions%rowtype; v_used integer; v_limit integer;
begin
 if p_player_id is null or p_request_id is null then raise exception 'Invalid rewarded ad session'; end if;
 perform 1 from public.player_progress where player_id=p_player_id for update;
 if not found then raise exception 'Player progress not found'; end if;
 update private.aquariva_rewarded_ad_sessions set status='expired'
  where player_id=p_player_id and status='pending' and expires_at<=now();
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

create or replace function public.complete_aquariva_rewarded_ad_session(p_telegram_id bigint)
returns jsonb language plpgsql security definer set search_path to 'public','private','pg_temp'
as $function$
declare v_player_id uuid; v_session private.aquariva_rewarded_ad_sessions%rowtype; v_limit integer; v_used integer; v_per_ad integer; v_hints integer;
begin
 if p_telegram_id is null or p_telegram_id<=0 then raise exception 'Invalid Telegram user'; end if;
 select id into v_player_id from public.players where telegram_id=p_telegram_id;
 if v_player_id is null then raise exception 'Player not found'; end if;
 perform 1 from public.player_progress where player_id=v_player_id for update;
 select * into v_session from private.aquariva_rewarded_ad_sessions where player_id=v_player_id and status='pending' and expires_at>now()
  order by created_at for update limit 1;
 if not found then return jsonb_build_object('granted',false,'reason','no_pending_session'); end if;
 select rewarded_ads_daily_limit,hints_per_verified_ad into v_limit,v_per_ad from private.aquariva_finance_settings where singleton=true;
 select count(*) into v_used from private.aquariva_rewarded_ad_claims where player_id=v_player_id and claim_type='rewarded_ad' and claim_date=(now() at time zone 'UTC')::date;
 if v_used>=coalesce(v_limit,3) then update private.aquariva_rewarded_ad_sessions set status='expired' where id=v_session.id; return jsonb_build_object('granted',false,'reason','daily_limit'); end if;
 update private.aquariva_rewarded_ad_sessions set status='completed',completed_at=now() where id=v_session.id;
 insert into private.aquariva_rewarded_ad_claims(player_id,claim_type,request_id,block_id) values(v_player_id,'rewarded_ad',v_session.request_id,'68114')
  on conflict (player_id,request_id) do nothing;
 if not found then return jsonb_build_object('granted',false,'reason','duplicate'); end if;
 update public.player_inventory set quantity=quantity+greatest(1,coalesce(v_per_ad,1)),updated_at=now() where player_id=v_player_id and item_key='hint';
 if not found then insert into public.player_inventory(player_id,item_key,quantity,updated_at) values(v_player_id,'hint',greatest(1,coalesce(v_per_ad,1)),now()); end if;
 select coalesce(max(quantity),0) into v_hints from public.player_inventory where player_id=v_player_id and item_key='hint';
 return jsonb_build_object('granted',true,'hints',v_hints,'daily_ad_claims',v_used+1);
end;
$function$;

revoke all on function public.start_aquariva_rewarded_ad_session(uuid,uuid) from public,anon,authenticated;
revoke all on function public.complete_aquariva_rewarded_ad_session(bigint) from public,anon,authenticated;
grant execute on function public.start_aquariva_rewarded_ad_session(uuid,uuid) to service_role;
grant execute on function public.complete_aquariva_rewarded_ad_session(bigint) to service_role;
