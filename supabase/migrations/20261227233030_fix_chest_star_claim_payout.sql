create or replace function public.claim_aquariva_chest(p_player_id uuid, p_chest_id uuid)
returns jsonb
language plpgsql
set search_path to 'public', 'pg_temp'
as $function$
declare
  v_chest public.aquariva_chests%rowtype;
  v_coins bigint;
  v_stars bigint;
  v_reset integer;
  v_coin_key text;
  v_star_key text;
begin
  select reset_count into v_reset
    from public.player_progress
   where player_id = p_player_id
   for update;
  if not found then
    raise exception 'Player progress not found';
  end if;

  select * into v_chest
    from public.aquariva_chests
   where id = p_chest_id
     and player_id = p_player_id
   for update;

  if not found or v_chest.status <> 'opening' then
    raise exception 'Chest is not opening';
  end if;
  if v_chest.reset_count <> v_reset then
    raise exception 'Chest belongs to an earlier reset cycle';
  end if;
  if v_chest.ready_at is null or v_chest.ready_at > now() then
    raise exception 'Chest is not ready';
  end if;

  update public.aquariva_chests
     set status = 'claimed',
         claimed_at = now()
   where id = p_chest_id;

  if coalesce(v_chest.reward_coins, 0) > 0 then
    v_coin_key := p_player_id::text || ':cycle:' || v_reset::text || ':chest:' || p_chest_id::text;
    if exists (
      select 1 from public.coin_ledger where idempotency_key = v_coin_key
    ) then
      raise exception 'Chest coin reward already claimed';
    end if;

    update public.player_progress
       set aqua_coins = aqua_coins + v_chest.reward_coins,
           updated_at = now()
     where player_id = p_player_id
     returning aqua_coins into v_coins;

    insert into public.coin_ledger(player_id, amount, reason, idempotency_key, metadata)
    values (
      p_player_id, v_chest.reward_coins, 'chest_reward', v_coin_key,
      jsonb_build_object('chest_type', v_chest.chest_type,
        'chest_id', p_chest_id, 'reset_count', v_reset)
    );
  else
    select aqua_coins into v_coins
      from public.player_progress where player_id = p_player_id;
  end if;

  if coalesce(v_chest.reward_stars, 0) > 0 then
    v_star_key := p_player_id::text || ':cycle:' || v_reset::text || ':chest:' || p_chest_id::text || ':stars';
    if exists (
      select 1 from public.star_ledger where idempotency_key = v_star_key
    ) then
      raise exception 'Chest Aqua Star reward already claimed';
    end if;

    update public.player_progress
       set stars_balance = stars_balance + v_chest.reward_stars,
           updated_at = now()
     where player_id = p_player_id
     returning stars_balance into v_stars;

    insert into public.star_ledger(player_id, amount, reason, idempotency_key, metadata)
    values (
      p_player_id, v_chest.reward_stars, 'chest_reward', v_star_key,
      jsonb_build_object('chest_type', v_chest.chest_type,
        'chest_id', p_chest_id, 'reset_count', v_reset)
    );
  else
    select stars_balance into v_stars
      from public.player_progress where player_id = p_player_id;
  end if;

  return jsonb_build_object(
    'claimed', true,
    'reward_coins', coalesce(v_chest.reward_coins, 0),
    'reward_stars', coalesce(v_chest.reward_stars, 0),
    'aqua_coins', v_coins,
    'stars_balance', v_stars
  );
end;
$function$;

revoke all on function public.claim_aquariva_chest(uuid, uuid) from public, anon, authenticated;
grant execute on function public.claim_aquariva_chest(uuid, uuid) to service_role;
