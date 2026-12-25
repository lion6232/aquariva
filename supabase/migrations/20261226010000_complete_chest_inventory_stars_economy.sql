-- AquaRiva chest storage, scheduled drops, fixed rewards and separate internal Stars ledger.
alter table public.player_progress add column if not exists stars_balance bigint not null default 0;
do $$ begin
 if not exists(select 1 from pg_constraint where conrelid='public.player_progress'::regclass and conname='player_progress_stars_balance_check') then
  alter table public.player_progress add constraint player_progress_stars_balance_check check(stars_balance>=0);
 end if;
end $$;
alter table public.aquariva_chests add column if not exists reward_stars integer not null default 0;
alter table public.aquariva_chests drop constraint if exists aquariva_chests_chest_type_check;
alter table public.aquariva_chests add constraint aquariva_chests_chest_type_check check(chest_type=any(array['normal','wood','mythic','legendary']));
alter table public.aquariva_chests drop constraint if exists aquariva_chests_status_check;
alter table public.aquariva_chests add constraint aquariva_chests_status_check check(status=any(array['stored','opening','claimed','burned']));
update public.aquariva_chests set chest_type='wood' where chest_type='normal' and status<>'claimed';
create table if not exists public.star_ledger(id uuid primary key default gen_random_uuid(),player_id uuid not null references public.players(id) on delete cascade,amount integer not null check(amount>0),reason text not null check(length(reason) between 2 and 80),idempotency_key text not null unique,metadata jsonb not null default '{}'::jsonb,created_at timestamptz not null default now());
alter table public.star_ledger enable row level security;
revoke all on public.star_ledger from anon,authenticated;
grant all on public.star_ledger to service_role;

CREATE OR REPLACE FUNCTION public.award_aquariva_chest_drop(p_player_id uuid, p_completed_level integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_next integer;
  v_count integer;
  v_type text;
  v_id uuid;
  v_delay integer;
  v_roll integer;
  v_reward_roll integer;
  v_reward_coins integer := 0;
  v_reward_stars integer := 0;
  v_capacity integer;
  v_occupied integer;
  v_status text;
  v_slot_max integer;
begin
  select next_chest_level,chest_drop_count into v_next,v_count
  from public.player_progress where player_id=p_player_id for update;
  if not found then raise exception 'Player progress not found'; end if;
  if p_completed_level is null or p_completed_level < 1 or p_completed_level > 10000 then
    raise exception 'Invalid completed level';
  end if;
  if p_completed_level < v_next then return null; end if;

  v_count := v_count + 1;
  if v_count = 1 then
    v_type := 'wood';
  else
    v_roll := floor(random()*10000)::integer;
    v_type := case when v_roll < 7000 then 'wood'
                   when v_roll < 9500 then 'mythic'
                   else 'legendary' end;
  end if;

  select coalesce(max(substring(item_key from '^cosmetic_chest_slot_([0-9]+)$')::integer),2)
    into v_slot_max
  from public.player_inventory
  where player_id=p_player_id and quantity > 0
    and item_key ~ '^cosmetic_chest_slot_[0-9]+$';
  v_capacity := least(9, greatest(2,coalesce(v_slot_max,2)) + 3);
  select count(*) into v_occupied from public.aquariva_chests
    where player_id=p_player_id and status in ('stored','opening');
  v_status := case when v_occupied >= v_capacity then 'burned' else 'stored' end;

  if v_status = 'stored' then
    v_reward_roll := floor(random()*10000)::integer;
    if v_type = 'wood' then
      if v_reward_roll < 5000 then v_reward_coins := 10+floor(random()*11)::integer;
      elsif v_reward_roll < 8000 then v_reward_coins := 21+floor(random()*10)::integer;
      elsif v_reward_roll < 9800 then v_reward_coins := 31+floor(random()*10)::integer;
      else v_reward_stars := 1; end if;
    elsif v_type = 'mythic' then
      if v_reward_roll < 4000 then v_reward_coins := 35+floor(random()*16)::integer;
      elsif v_reward_roll < 7500 then v_reward_coins := 51+floor(random()*20)::integer;
      elsif v_reward_roll < 9500 then v_reward_coins := 71+floor(random()*20)::integer;
      elsif v_reward_roll < 9900 then v_reward_stars := 1;
      elsif v_reward_roll < 9975 then v_reward_stars := 2;
      else v_reward_stars := 3; end if;
    else
      if v_reward_roll < 3500 then v_reward_coins := 70+floor(random()*21)::integer;
      elsif v_reward_roll < 6500 then v_reward_coins := 91+floor(random()*20)::integer;
      elsif v_reward_roll < 8500 then v_reward_coins := 111+floor(random()*20)::integer;
      elsif v_reward_roll < 9500 then v_reward_coins := 131+floor(random()*20)::integer;
      elsif v_reward_roll < 9750 then v_reward_stars := 1;
      elsif v_reward_roll < 9875 then v_reward_stars := 3;
      elsif v_reward_roll < 9975 then v_reward_stars := 5;
      else v_reward_stars := 10; end if;
    end if;
  end if;

  insert into public.aquariva_chests(player_id,chest_type,status,reward_coins,reward_stars)
  values(p_player_id,v_type,v_status,v_reward_coins,v_reward_stars)
  returning id into v_id;

  v_delay := 6 + floor(random()*5)::integer;
  update public.player_progress
  set chest_drop_count=v_count,
      next_chest_level=least(10000,p_completed_level+v_delay),
      updated_at=now()
  where player_id=p_player_id;

  return jsonb_build_object(
    'id',v_id,'chest_type',v_type,'status',v_status,
    'burned',v_status='burned','capacity',v_capacity,
    'occupied',case when v_status='stored' then v_occupied+1 else v_occupied end,
    'next_chest_level',least(10000,p_completed_level+v_delay)
  );
end;
$function$


CREATE OR REPLACE FUNCTION public.claim_aquariva_chest(p_player_id uuid, p_chest_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_chest public.aquariva_chests%rowtype;
  v_coins bigint;
  v_stars bigint;
begin
  perform 1 from public.player_progress where player_id=p_player_id for update;
  if not found then raise exception 'Player progress not found'; end if;
  select * into v_chest from public.aquariva_chests
    where id=p_chest_id and player_id=p_player_id for update;
  if not found or v_chest.status <> 'opening' then raise exception 'Chest is not opening'; end if;
  if v_chest.ready_at is null or v_chest.ready_at > now() then raise exception 'Chest is not ready'; end if;

  update public.aquariva_chests
    set status='claimed',claimed_at=now()
    where id=p_chest_id;

  if coalesce(v_chest.reward_coins,0) > 0 then
    update public.player_progress set aqua_coins=aqua_coins+v_chest.reward_coins,updated_at=now()
      where player_id=p_player_id returning aqua_coins into v_coins;
    insert into public.coin_ledger(player_id,amount,reason,idempotency_key,metadata)
      values(p_player_id,v_chest.reward_coins,'chest_reward',
        p_player_id::text||':chest:'||p_chest_id::text,
        jsonb_build_object('chest_type',v_chest.chest_type,'chest_id',p_chest_id));
  else
    select aqua_coins into v_coins from public.player_progress where player_id=p_player_id;
  end if;

  if coalesce(v_chest.reward_stars,0) > 0 then
    update public.player_progress set stars_balance=stars_balance+v_chest.reward_stars,updated_at=now()
      where player_id=p_player_id returning stars_balance into v_stars;
    insert into public.star_ledger(player_id,amount,reason,idempotency_key,metadata)
      values(p_player_id,v_chest.reward_stars,'chest_reward',
        p_player_id::text||':chest:'||p_chest_id::text,
        jsonb_build_object('chest_type',v_chest.chest_type,'chest_id',p_chest_id));
  else
    select stars_balance into v_stars from public.player_progress where player_id=p_player_id;
  end if;

  return jsonb_build_object('claimed',true,'reward_coins',coalesce(v_chest.reward_coins,0),
    'reward_stars',coalesce(v_chest.reward_stars,0),'aqua_coins',v_coins,'stars_balance',v_stars);
end;
$function$


CREATE OR REPLACE FUNCTION public.start_aquariva_chest(p_player_id uuid, p_chest_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare v_chest public.aquariva_chests%rowtype; v_hours integer;
begin
  perform 1 from public.player_progress where player_id=p_player_id for update;
  if not found then raise exception 'Player progress not found'; end if;
  select * into v_chest from public.aquariva_chests
    where id=p_chest_id and player_id=p_player_id for update;
  if not found or v_chest.status <> 'stored' then raise exception 'Chest is not available'; end if;
  if exists(select 1 from public.aquariva_chests where player_id=p_player_id and status='opening') then
    raise exception 'Another chest is already opening';
  end if;
  v_hours := case when v_chest.chest_type in ('normal','wood') then 1
                  when v_chest.chest_type='mythic' then 6 else 12 end;
  update public.aquariva_chests
    set status='opening',opened_at=now(),ready_at=now()+make_interval(hours=>v_hours)
    where id=p_chest_id;
  return jsonb_build_object('id',p_chest_id,'chest_type',v_chest.chest_type,
    'status','opening','ready_at',now()+make_interval(hours=>v_hours));
end;
$function$

