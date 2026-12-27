-- Stage 4: AdsGram rewarded hints with server-side daily limits and idempotency.
create table if not exists private.aquariva_rewarded_ad_claims (
  id uuid primary key default gen_random_uuid(),
  player_id uuid not null references public.players(id) on delete cascade,
  claim_type text not null check (claim_type in ('rewarded_ad','daily_free')),
  request_id uuid not null,
  block_id text,
  claim_date date not null default ((now() at time zone 'UTC')::date),
  created_at timestamptz not null default now(),
  constraint aquariva_rewarded_ad_claims_player_request_uq unique (player_id, request_id)
);
create unique index if not exists aquariva_rewarded_ad_claims_daily_free_uq
  on private.aquariva_rewarded_ad_claims(player_id, claim_date)
  where claim_type = 'daily_free';
create index if not exists aquariva_rewarded_ad_claims_daily_ads_idx
  on private.aquariva_rewarded_ad_claims(player_id, claim_date, claim_type);

alter table private.aquariva_rewarded_ad_claims enable row level security;
alter table private.aquariva_rewarded_ad_claims force row level security;
revoke all on private.aquariva_rewarded_ad_claims from public, anon, authenticated;
grant all on private.aquariva_rewarded_ad_claims to service_role;

create or replace function public.claim_aquariva_ad_hint(
  p_player_id uuid, p_request_id uuid, p_block_id text
) returns jsonb
language plpgsql
security definer
set search_path to public, private, pg_temp
as $function$
declare
  v_limit integer;
  v_per_ad integer;
  v_used integer;
  v_hints integer;
  v_existing uuid;
begin
  if p_player_id is null or p_request_id is null or p_block_id <> '68114' then
    raise exception 'Invalid rewarded ad claim';
  end if;
  perform 1 from public.player_progress where player_id = p_player_id for update;
  if not found then raise exception 'Player progress not found'; end if;

  select id into v_existing
    from private.aquariva_rewarded_ad_claims
   where player_id = p_player_id and request_id = p_request_id;
  if found then
    select coalesce(max(quantity),0) into v_hints
      from public.player_inventory where player_id=p_player_id and item_key='hint';
    select count(*) into v_used from private.aquariva_rewarded_ad_claims
     where player_id=p_player_id and claim_type='rewarded_ad'
       and claim_date=(now() at time zone 'UTC')::date;
    return jsonb_build_object('granted',false,'duplicate',true,'hints',v_hints,'daily_ad_claims',v_used);
  end if;

  select rewarded_ads_daily_limit, hints_per_verified_ad
    into v_limit, v_per_ad
    from private.aquariva_finance_settings where singleton=true;
  v_limit := greatest(0,coalesce(v_limit,3));
  v_per_ad := greatest(1,coalesce(v_per_ad,1));
  select count(*) into v_used from private.aquariva_rewarded_ad_claims
   where player_id=p_player_id and claim_type='rewarded_ad'
     and claim_date=(now() at time zone 'UTC')::date;
  if v_used >= v_limit then raise exception 'Daily rewarded hint limit reached'; end if;

  insert into private.aquariva_rewarded_ad_claims(player_id,claim_type,request_id,block_id)
  values(p_player_id,'rewarded_ad',p_request_id,p_block_id);

  update public.player_inventory
     set quantity=quantity+v_per_ad, updated_at=now()
   where player_id=p_player_id and item_key='hint';
  if not found then
    insert into public.player_inventory(player_id,item_key,quantity,updated_at)
    values(p_player_id,'hint',v_per_ad,now());
  end if;
  select coalesce(max(quantity),0) into v_hints
    from public.player_inventory where player_id=p_player_id and item_key='hint';
  return jsonb_build_object('granted',true,'duplicate',false,'hints',v_hints,'daily_ad_claims',v_used+1,'daily_ad_limit',v_limit);
end;
$function$;

create or replace function public.claim_aquariva_daily_hint(p_player_id uuid)
returns jsonb
language plpgsql
security definer
set search_path to public, private, pg_temp
as $function$
declare
  v_free_limit integer;
  v_inserted uuid;
  v_hints integer;
begin
  if p_player_id is null then raise exception 'Invalid player'; end if;
  perform 1 from public.player_progress where player_id=p_player_id for update;
  if not found then raise exception 'Player progress not found'; end if;
  select greatest(0,coalesce(free_daily_hints,1)) into v_free_limit
    from private.aquariva_finance_settings where singleton=true;
  if v_free_limit < 1 then raise exception 'Daily free hint is disabled'; end if;

  insert into private.aquariva_rewarded_ad_claims(player_id,claim_type,request_id,block_id)
  values(p_player_id,'daily_free',gen_random_uuid(),null)
  on conflict (player_id,claim_date) where claim_type='daily_free' do nothing
  returning id into v_inserted;
  if v_inserted is null then
    select coalesce(max(quantity),0) into v_hints from public.player_inventory
     where player_id=p_player_id and item_key='hint';
    return jsonb_build_object('granted',false,'duplicate',true,'hints',v_hints);
  end if;

  update public.player_inventory set quantity=quantity+1,updated_at=now()
   where player_id=p_player_id and item_key='hint';
  if not found then
    insert into public.player_inventory(player_id,item_key,quantity,updated_at)
    values(p_player_id,'hint',1,now());
  end if;
  select coalesce(max(quantity),0) into v_hints from public.player_inventory
   where player_id=p_player_id and item_key='hint';
  return jsonb_build_object('granted',true,'duplicate',false,'hints',v_hints);
end;
$function$;

create or replace function public.get_aquariva_hint_status(p_player_id uuid)
returns jsonb
language plpgsql
security definer
set search_path to public, private, pg_temp
as $function$
declare
  v_hints integer;
  v_used integer;
  v_limit integer;
  v_free_claimed boolean;
begin
  select coalesce(max(quantity),0) into v_hints from public.player_inventory
   where player_id=p_player_id and item_key='hint';
  select count(*) into v_used from private.aquariva_rewarded_ad_claims
   where player_id=p_player_id and claim_type='rewarded_ad'
     and claim_date=(now() at time zone 'UTC')::date;
  select rewarded_ads_daily_limit into v_limit
   from private.aquariva_finance_settings where singleton=true;
  select exists(select 1 from private.aquariva_rewarded_ad_claims
   where player_id=p_player_id and claim_type='daily_free'
     and claim_date=(now() at time zone 'UTC')::date) into v_free_claimed;
  return jsonb_build_object('hints',v_hints,'daily_ad_claims',v_used,
    'daily_ad_limit',coalesce(v_limit,3),'daily_free_claimed',v_free_claimed);
end;
$function$;

revoke all on function public.claim_aquariva_ad_hint(uuid,uuid,text) from public, anon, authenticated;
revoke all on function public.claim_aquariva_daily_hint(uuid) from public, anon, authenticated;
revoke all on function public.get_aquariva_hint_status(uuid) from public, anon, authenticated;
grant execute on function public.claim_aquariva_ad_hint(uuid,uuid,text) to service_role;
grant execute on function public.claim_aquariva_daily_hint(uuid) to service_role;
grant execute on function public.get_aquariva_hint_status(uuid) to service_role;
