-- Stage 3: tune AquaRiva chest Aqua Star odds.
-- Preserve chest drop cadence, chest type odds, inventory handling, timers,
-- and the existing Aqua Coin reward distribution. Aqua Stars use an
-- independent roll, so a chest may award both currencies.

create or replace function public.award_aquariva_chest_drop(
  p_player_id uuid,
  p_completed_level integer
)
returns jsonb
language plpgsql
set search_path to 'public', 'pg_temp'
as $function$
declare
  v_next integer;
  v_count integer;
  v_type text;
  v_id uuid;
  v_delay integer;
  v_roll integer;
  v_coin_roll integer;
  v_star_roll integer;
  v_reward_coins integer := 0;
  v_reward_stars integer := 0;
  v_capacity integer;
  v_occupied integer;
  v_status text;
  v_slot_max integer;
  v_balance bigint;
  v_slot_price integer;
  v_pending_id uuid;
begin
  select next_chest_level, chest_drop_count
    into v_next, v_count
    from public.player_progress
   where player_id = p_player_id
   for update;

  if not found then
    raise exception 'Player progress not found';
  end if;

  if p_completed_level is null or p_completed_level < 1 or p_completed_level > 10000 then
    raise exception 'Invalid completed level';
  end if;

  if p_completed_level < v_next then
    return null;
  end if;

  select id into v_pending_id
    from public.aquariva_chests
   where player_id = p_player_id and status = 'pending'
   limit 1;

  if v_pending_id is not null then
    return null;
  end if;

  v_count := v_count + 1;

  if v_count = 1 then
    v_type := 'wood';
  else
    v_roll := floor(random() * 10000)::integer;
    v_type := case
      when v_roll < 7000 then 'wood'
      when v_roll < 9500 then 'mythic'
      else 'legendary'
    end;
  end if;

  select coalesce(max(substring(item_key from '^cosmetic_chest_slot_([0-9]+)$')::integer), 2)
    into v_slot_max
    from public.player_inventory
   where player_id = p_player_id
     and quantity > 0
     and item_key ~ '^cosmetic_chest_slot_[0-9]+$';

  v_capacity := least(9, greatest(2, coalesce(v_slot_max, 2)));

  select count(*) into v_occupied
    from public.aquariva_chests
   where player_id = p_player_id
     and status in ('stored', 'opening');

  v_slot_price := case
    when v_capacity < 9 then (100::bigint * power(2::numeric, v_capacity - 2))::integer
    else null
  end;

  select aqua_coins into v_balance
    from public.player_progress
   where player_id = p_player_id;

  if v_occupied < v_capacity then
    v_status := 'stored';
  elsif v_capacity < 9 and v_balance >= v_slot_price then
    v_status := 'pending';
  else
    v_status := 'burned';
  end if;

  if v_status <> 'burned' then
    -- Existing Aqua Coin probabilities and reward ranges remain unchanged.
    v_coin_roll := floor(random() * 10000)::integer;

    if v_type = 'wood' then
      if v_coin_roll < 5000 then
        v_reward_coins := 10 + floor(random() * 11)::integer;
      elsif v_coin_roll < 8000 then
        v_reward_coins := 21 + floor(random() * 10)::integer;
      elsif v_coin_roll < 9800 then
        v_reward_coins := 31 + floor(random() * 10)::integer;
      end if;

    elsif v_type = 'mythic' then
      if v_coin_roll < 4000 then
        v_reward_coins := 35 + floor(random() * 16)::integer;
      elsif v_coin_roll < 7500 then
        v_reward_coins := 51 + floor(random() * 20)::integer;
      elsif v_coin_roll < 9500 then
        v_reward_coins := 71 + floor(random() * 20)::integer;
      end if;

    else
      if v_coin_roll < 3500 then
        v_reward_coins := 70 + floor(random() * 21)::integer;
      elsif v_coin_roll < 6500 then
        v_reward_coins := 91 + floor(random() * 20)::integer;
      elsif v_coin_roll < 8500 then
        v_reward_coins := 111 + floor(random() * 20)::integer;
      elsif v_coin_roll < 9500 then
        v_reward_coins := 131 + floor(random() * 20)::integer;
      end if;
    end if;

    -- Independent Aqua Star roll. Thresholds are in basis points (1/100%).
    v_star_roll := floor(random() * 10000)::integer;

    if v_type = 'wood' then
      -- 5%: 1 Aqua Star.
      if v_star_roll < 500 then
        v_reward_stars := 1;
      end if;

    elsif v_type = 'mythic' then
      -- 8%: 1 Star; 2%: 2 Stars; 0.5%: 3 Stars.
      if v_star_roll < 800 then
        v_reward_stars := 1;
      elsif v_star_roll < 1000 then
        v_reward_stars := 2;
      elsif v_star_roll < 1050 then
        v_reward_stars := 3;
      end if;

    else
      -- 10%: 1 Star; 5%: 3 Stars; 2%: 5 Stars; 1%: 10 Stars.
      if v_star_roll < 1000 then
        v_reward_stars := 1;
      elsif v_star_roll < 1500 then
        v_reward_stars := 3;
      elsif v_star_roll < 1700 then
        v_reward_stars := 5;
      elsif v_star_roll < 1800 then
        v_reward_stars := 10;
      end if;
    end if;
  end if;

  insert into public.aquariva_chests(player_id, chest_type, status, reward_coins, reward_stars)
  values (p_player_id, v_type, v_status, v_reward_coins, v_reward_stars)
  returning id into v_id;

  v_delay := 6 + floor(random() * 5)::integer;

  update public.player_progress
     set chest_drop_count = v_count,
         next_chest_level = least(10000, p_completed_level + v_delay),
         updated_at = now()
   where player_id = p_player_id;

  return jsonb_build_object(
    'id', v_id,
    'chest_type', v_type,
    'status', v_status,
    'pending', v_status = 'pending',
    'burned', v_status = 'burned',
    'capacity', v_capacity,
    'occupied', case when v_status = 'stored' then v_occupied + 1 else v_occupied end,
    'slotPrice', case when v_status = 'pending' then v_slot_price else null end,
    'next_chest_level', least(10000, p_completed_level + v_delay)
  );
end;
$function$;
