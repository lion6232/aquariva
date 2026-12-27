-- AquaRiva: cycle-safe level completion, reward claims, and full gameplay reset.
alter table public.level_completions drop constraint if exists level_completions_pkey;
alter table public.level_completions add constraint level_completions_pkey primary key (player_id, level_number, reset_count);

CREATE OR REPLACE FUNCTION public.award_aquariva_achievements(p_player_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  total_count integer;
  current_reset integer;
  item record;
  inserted_id uuid;
  reward_key text;
  awards jsonb := '[]'::jsonb;
begin
  select reset_count into current_reset
    from public.player_progress where player_id = p_player_id for update;
  if not found then raise exception 'Player progress not found'; end if;

  select count(*) into total_count
    from public.level_completions
   where player_id = p_player_id and reset_count = current_reset;

  for item in select * from (values
    ('first_level',1,20),('five_levels',5,40),('ten_levels',10,75),
    ('twenty_five_levels',25,150),('fifty_levels',50,300),('hundred_levels',100,750)
  ) as v(achievement_key, target_count, reward_amount)
  loop
    if total_count >= item.target_count then
      insert into public.achievement_claims(player_id, achievement_key, amount, reset_count)
      values (p_player_id, item.achievement_key, item.reward_amount, current_reset)
      on conflict (player_id, reset_count, achievement_key) do nothing
      returning id into inserted_id;

      if inserted_id is not null then
        reward_key := p_player_id::text || ':cycle:' || current_reset::text ||
                      ':achievement:' || item.achievement_key;
        if exists (select 1 from public.coin_ledger where idempotency_key = reward_key) then
          raise exception 'Achievement reward key already used in this cycle';
        end if;
        update public.player_progress
           set aqua_coins = aqua_coins + item.reward_amount, updated_at = now()
         where player_id = p_player_id;
        insert into public.coin_ledger(player_id, amount, reason, idempotency_key, metadata)
        values (p_player_id, item.reward_amount, 'achievement_reward', reward_key,
          jsonb_build_object('achievement', item.achievement_key,
            'target', item.target_count, 'reset_count', current_reset));
        awards := awards || jsonb_build_array(
          jsonb_build_object('key', item.achievement_key, 'reward', item.reward_amount)
        );
      end if;
      inserted_id := null;
    end if;
  end loop;
  return awards;
end;
$function$;

CREATE OR REPLACE FUNCTION public.award_aquariva_level(p_player_id uuid, p_level_number integer, p_moves integer, p_reward integer, p_extra_tube boolean DEFAULT false)
 RETURNS boolean
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  inserted_player_id uuid;
  expected_level integer;
  current_reset integer;
  active_count integer;
  has_active boolean;
  reward_key text;
begin
  if p_player_id is null or p_level_number < 1 or p_moves < 0
     or p_reward < 1 or p_reward > 1000 then
    raise exception 'Invalid level reward parameters';
  end if;

  select current_level, reset_count
    into expected_level, current_reset
    from public.player_progress
   where player_id = p_player_id
   for update;
  if not found then raise exception 'Player progress not found'; end if;
  if p_level_number <> expected_level then return false; end if;

  reward_key := p_player_id::text || ':cycle:' || current_reset::text ||
                ':level:' || p_level_number::text;
  if exists (select 1 from public.coin_ledger where idempotency_key = reward_key) then
    return false;
  end if;

  insert into public.level_completions(player_id, level_number, moves, reward_coins, reset_count)
  values (p_player_id, p_level_number, p_moves, p_reward, current_reset)
  on conflict (player_id, level_number, reset_count) do nothing
  returning player_id into inserted_player_id;
  if inserted_player_id is null then return false; end if;

  select exists (
    select 1 from public.player_inventory
     where player_id = p_player_id and item_key = 'active_extra_tube' and quantity > 0
  ) into has_active;
  if p_extra_tube and not has_active then
    raise exception 'Extra tube activation not found';
  end if;
  if has_active then
    update public.player_inventory
       set quantity = quantity - 1, updated_at = now()
     where player_id = p_player_id and item_key = 'active_extra_tube' and quantity > 0
     returning quantity into active_count;
  end if;

  update public.player_progress
     set current_level = current_level + 1,
         best_level = greatest(best_level, p_level_number),
         aqua_coins = aqua_coins + p_reward,
         updated_at = now()
   where player_id = p_player_id;

  insert into public.coin_ledger(player_id, amount, reason, idempotency_key, metadata)
  values (
    p_player_id, p_reward, 'level_completion', reward_key,
    jsonb_build_object('level', p_level_number, 'moves', p_moves,
      'reset_count', current_reset, 'extra_tube_used', p_extra_tube,
      'extra_tube_activated', has_active)
  );
  return true;
end;
$function$;

CREATE OR REPLACE FUNCTION public.claim_aquariva_mission(p_player_id uuid, p_mission_key text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  utc_today date := (now() at time zone 'utc')::date;
  utc_week date := date_trunc('week', now() at time zone 'utc')::date;
  period_date date;
  required_count integer;
  reward_amount integer;
  completed_count integer;
  current_reset integer;
  inserted_id uuid;
  reward_key text;
begin
  select reset_count into current_reset
    from public.player_progress where player_id = p_player_id for update;
  if not found then raise exception 'Player progress not found'; end if;

  if p_mission_key = 'daily_1_level' then period_date := utc_today; required_count := 1; reward_amount := 15;
  elsif p_mission_key = 'daily_3_levels' then period_date := utc_today; required_count := 3; reward_amount := 40;
  elsif p_mission_key = 'weekly_5_levels' then period_date := utc_week; required_count := 5; reward_amount := 100;
  else raise exception 'Unknown mission'; end if;

  select count(*) into completed_count from public.level_completions
   where player_id = p_player_id
     and reset_count = current_reset
     and completed_at >= (period_date::timestamp at time zone 'utc');
  if completed_count < required_count then raise exception 'Mission requirements not met'; end if;

  insert into public.mission_claims(player_id, mission_key, period_start, amount, reset_count)
  values (p_player_id, p_mission_key, period_date, reward_amount, current_reset)
  on conflict (player_id, reset_count, mission_key, period_start) do nothing
  returning id into inserted_id;
  if inserted_id is null then return jsonb_build_object('awarded', false, 'reward', 0); end if;

  reward_key := p_player_id::text || ':cycle:' || current_reset::text ||
                ':mission:' || p_mission_key || ':' || period_date::text;
  if exists (select 1 from public.coin_ledger where idempotency_key = reward_key) then
    raise exception 'Mission reward key already used in this cycle';
  end if;
  update public.player_progress set aqua_coins = aqua_coins + reward_amount, updated_at = now()
   where player_id = p_player_id;
  insert into public.coin_ledger(player_id, amount, reason, idempotency_key, metadata)
  values (p_player_id, reward_amount, 'mission_reward', reward_key,
    jsonb_build_object('mission', p_mission_key, 'period_start', period_date,
      'reset_count', current_reset));
  return jsonb_build_object('awarded', true, 'reward', reward_amount,
    'reset_count', current_reset);
end;
$function$;

CREATE OR REPLACE FUNCTION public.reset_aquariva_progress(p_player_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'private', 'pg_temp'
AS $function$
declare
  v_progress jsonb;
  v_reset integer;
  v_next_reset integer;
  v_coin_net bigint;
  v_star_net bigint;
  v_coin_adjustment bigint;
  v_star_adjustment bigint;
begin
  if p_player_id is null then raise exception 'Player id is required'; end if;

  select reset_count into v_reset
    from public.player_progress
   where player_id = p_player_id for update;
  if not found then raise exception 'Player progress not found'; end if;
  v_next_reset := v_reset + 1;

  select coalesce(sum(amount), 0) into v_coin_net
    from public.coin_ledger where player_id = p_player_id;
  select coalesce(sum(amount), 0) +
         coalesce((select sum(case when direction = 'credit' then amount_stars
                                   else -amount_stars end)
                   from private.aquariva_star_redemption_ledger
                   where player_id = p_player_id), 0)
    into v_star_net
    from public.star_ledger where player_id = p_player_id;

  if abs(v_star_net) > 2147483647 then
    raise exception 'Aqua Stars balance exceeds correction ledger capacity';
  end if;

  -- Remove only gameplay state. Keep financial ledgers, paid orders, referral
  -- and daily/ad anti-replay claims, redemption requests, and security audit.
  delete from public.game_sessions where player_id = p_player_id;
  delete from public.level_completions where player_id = p_player_id;
  delete from public.achievement_claims where player_id = p_player_id;
  delete from public.mission_claims where player_id = p_player_id;
  delete from public.aquariva_chests where player_id = p_player_id;
  delete from public.player_inventory where player_id = p_player_id;
  delete from private.aquariva_rewarded_ad_sessions where player_id = p_player_id;

  -- A pending invoice is no longer redeemable after reset; paid rows stay as history.
  update public.vip_orders
     set status = 'expired'
   where player_id = p_player_id and status = 'pending';

  if v_coin_net <> 0 then
    v_coin_adjustment := -v_coin_net;
    insert into public.coin_ledger(player_id, amount, reason, idempotency_key, metadata)
    values (p_player_id, v_coin_adjustment, 'account_reset_adjustment',
      p_player_id::text || ':reset:' || v_next_reset::text || ':coins',
      jsonb_build_object('reset_count', v_next_reset,
        'pre_reset_ledger_net', v_coin_net, 'balance_after_reset', 0));
  end if;

  if v_star_net <> 0 then
    v_star_adjustment := -v_star_net;
    insert into public.star_ledger(player_id, amount, reason, idempotency_key, metadata)
    values (p_player_id, v_star_adjustment::integer, 'account_reset_adjustment',
      p_player_id::text || ':reset:' || v_next_reset::text || ':stars',
      jsonb_build_object('reset_count', v_next_reset,
        'pre_reset_ledger_net', v_star_net, 'balance_after_reset', 0));
  end if;

  update public.players set vip_expires_at = null, updated_at = now()
   where id = p_player_id;

  update public.player_progress
     set current_level = 1,
         best_level = 0,
         aqua_coins = 0,
         stars_balance = 0,
         next_chest_level = 4,
         chest_drop_count = 0,
         reset_count = v_next_reset,
         updated_at = now()
   where player_id = p_player_id
   returning jsonb_build_object(
     'current_level', current_level,
     'best_level', best_level,
     'aqua_coins', aqua_coins,
     'stars_balance', stars_balance,
     'next_chest_level', next_chest_level,
     'chest_drop_count', chest_drop_count,
     'reset_count', reset_count
   ) into v_progress;

  return jsonb_build_object('reset', true, 'progress', v_progress,
    'reset_count', v_next_reset);
end;
$function$;

revoke all on function public.reset_aquariva_progress(uuid) from public, anon, authenticated;
grant execute on function public.reset_aquariva_progress(uuid) to service_role;
