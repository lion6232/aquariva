create table if not exists public.mission_claims (
  id uuid primary key default gen_random_uuid(),
  player_id uuid not null references public.players(id) on delete cascade,
  mission_key text not null check (mission_key in ('daily_1_level','daily_3_levels','weekly_5_levels')),
  period_start date not null,
  amount integer not null check (amount > 0),
  created_at timestamptz not null default now(),
  unique (player_id, mission_key, period_start)
);
create index if not exists mission_claims_player_period_idx on public.mission_claims(player_id, period_start desc);
create table if not exists public.achievement_claims (
  id uuid primary key default gen_random_uuid(),
  player_id uuid not null references public.players(id) on delete cascade,
  achievement_key text not null check (achievement_key in ('first_level','five_levels','ten_levels','twenty_five_levels','fifty_levels','hundred_levels')),
  amount integer not null check (amount > 0),
  created_at timestamptz not null default now(),
  unique (player_id, achievement_key)
);
alter table public.mission_claims enable row level security;
alter table public.achievement_claims enable row level security;
revoke all on table public.mission_claims, public.achievement_claims from anon, authenticated;
grant all on table public.mission_claims, public.achievement_claims to service_role;

create or replace function public.get_aquariva_tasks(p_player_id uuid)
returns jsonb
language plpgsql
security invoker
set search_path = public, pg_temp
as $$
declare
  utc_today date := (now() at time zone 'utc')::date;
  utc_week date := date_trunc('week', now() at time zone 'utc')::date;
  daily_count integer;
  weekly_count integer;
  total_count integer;
  claimed jsonb;
  achievements jsonb;
begin
  select count(*) into daily_count from public.level_completions
   where player_id = p_player_id and completed_at >= (utc_today::timestamp at time zone 'utc');
  select count(*) into weekly_count from public.level_completions
   where player_id = p_player_id and completed_at >= (utc_week::timestamp at time zone 'utc');
  select count(*) into total_count from public.level_completions where player_id = p_player_id;
  select coalesce(jsonb_agg(jsonb_build_object('key', mission_key, 'period_start', period_start)), '[]'::jsonb)
    into claimed from public.mission_claims
   where player_id = p_player_id and ((mission_key like 'daily_%' and period_start = utc_today) or (mission_key = 'weekly_5_levels' and period_start = utc_week));
  select coalesce(jsonb_agg(achievement_key), '[]'::jsonb) into achievements
    from public.achievement_claims where player_id = p_player_id;
  return jsonb_build_object(
    'daily_count', daily_count, 'weekly_count', weekly_count, 'total_count', total_count,
    'claimed_missions', claimed, 'claimed_achievements', achievements,
    'missions', jsonb_build_array(
      jsonb_build_object('key','daily_1_level','progress',least(daily_count,1),'target',1,'reward',15,'period_start',utc_today),
      jsonb_build_object('key','daily_3_levels','progress',least(daily_count,3),'target',3,'reward',40,'period_start',utc_today),
      jsonb_build_object('key','weekly_5_levels','progress',least(weekly_count,5),'target',5,'reward',100,'period_start',utc_week)
    ),
    'achievements', jsonb_build_array(
      jsonb_build_object('key','first_level','progress',least(total_count,1),'target',1,'reward',20),
      jsonb_build_object('key','five_levels','progress',least(total_count,5),'target',5,'reward',40),
      jsonb_build_object('key','ten_levels','progress',least(total_count,10),'target',10,'reward',75),
      jsonb_build_object('key','twenty_five_levels','progress',least(total_count,25),'target',25,'reward',150),
      jsonb_build_object('key','fifty_levels','progress',least(total_count,50),'target',50,'reward',300),
      jsonb_build_object('key','hundred_levels','progress',least(total_count,100),'target',100,'reward',750)
    )
  );
end;
$$;

create or replace function public.claim_aquariva_mission(p_player_id uuid, p_mission_key text)
returns jsonb
language plpgsql
security invoker
set search_path = public, pg_temp
as $$
declare
  utc_today date := (now() at time zone 'utc')::date;
  utc_week date := date_trunc('week', now() at time zone 'utc')::date;
  period_date date;
  required_count integer;
  reward_amount integer;
  completed_count integer;
  inserted_id uuid;
begin
  perform 1 from public.player_progress where player_id = p_player_id for update;
  if not found then raise exception 'Player progress not found'; end if;
  if p_mission_key = 'daily_1_level' then period_date := utc_today; required_count := 1; reward_amount := 15;
  elsif p_mission_key = 'daily_3_levels' then period_date := utc_today; required_count := 3; reward_amount := 40;
  elsif p_mission_key = 'weekly_5_levels' then period_date := utc_week; required_count := 5; reward_amount := 100;
  else raise exception 'Unknown mission'; end if;
  if p_mission_key = 'weekly_5_levels' then
    select count(*) into completed_count from public.level_completions where player_id=p_player_id and completed_at >= (period_date::timestamp at time zone 'utc');
  else
    select count(*) into completed_count from public.level_completions where player_id=p_player_id and completed_at >= (period_date::timestamp at time zone 'utc');
  end if;
  if completed_count < required_count then raise exception 'Mission requirements not met'; end if;
  insert into public.mission_claims(player_id,mission_key,period_start,amount)
  values(p_player_id,p_mission_key,period_date,reward_amount)
  on conflict(player_id,mission_key,period_start) do nothing
  returning id into inserted_id;
  if inserted_id is null then
    return jsonb_build_object('awarded',false,'reward',0);
  end if;
  update public.player_progress set aqua_coins=aqua_coins+reward_amount,updated_at=now() where player_id=p_player_id;
  insert into public.coin_ledger(player_id,amount,reason,idempotency_key,metadata)
  values(p_player_id,reward_amount,'mission_reward',p_player_id::text||':mission:'||p_mission_key||':'||period_date::text,jsonb_build_object('mission',p_mission_key,'period_start',period_date));
  return jsonb_build_object('awarded',true,'reward',reward_amount);
end;
$$;

create or replace function public.award_aquariva_achievements(p_player_id uuid)
returns jsonb
language plpgsql
security invoker
set search_path = public, pg_temp
as $$
declare
  total_count integer;
  item record;
  inserted_id uuid;
  awards jsonb := '[]'::jsonb;
begin
  perform 1 from public.player_progress where player_id=p_player_id for update;
  if not found then raise exception 'Player progress not found'; end if;
  select count(*) into total_count from public.level_completions where player_id=p_player_id;
  for item in select * from (values
    ('first_level',1,20),('five_levels',5,40),('ten_levels',10,75),
    ('twenty_five_levels',25,150),('fifty_levels',50,300),('hundred_levels',100,750)
  ) as v(achievement_key, target_count, reward_amount)
  loop
    if total_count >= item.target_count then
      insert into public.achievement_claims(player_id,achievement_key,amount)
      values(p_player_id,item.achievement_key,item.reward_amount)
      on conflict(player_id,achievement_key) do nothing returning id into inserted_id;
      if inserted_id is not null then
        update public.player_progress set aqua_coins=aqua_coins+item.reward_amount,updated_at=now() where player_id=p_player_id;
        insert into public.coin_ledger(player_id,amount,reason,idempotency_key,metadata)
        values(p_player_id,item.reward_amount,'achievement_reward',p_player_id::text||':achievement:'||item.achievement_key,jsonb_build_object('achievement',item.achievement_key,'target',item.target_count));
        awards := awards || jsonb_build_array(jsonb_build_object('key',item.achievement_key,'reward',item.reward_amount));
      end if;
      inserted_id := null;
    end if;
  end loop;
  return awards;
end;
$$;

revoke all on function public.get_aquariva_tasks(uuid) from public, anon, authenticated;
revoke all on function public.claim_aquariva_mission(uuid,text) from public, anon, authenticated;
revoke all on function public.award_aquariva_achievements(uuid) from public, anon, authenticated;
grant execute on function public.get_aquariva_tasks(uuid), public.claim_aquariva_mission(uuid,text), public.award_aquariva_achievements(uuid) to service_role;
