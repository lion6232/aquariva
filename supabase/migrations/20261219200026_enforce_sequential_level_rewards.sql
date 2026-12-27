-- Prevent rewards for levels that are not the player's current level.
-- The row lock makes the progression check atomic with the reward write.
create or replace function public.award_aquariva_level(
  p_player_id uuid,
  p_level_number integer,
  p_moves integer,
  p_reward integer
) returns boolean
language plpgsql
security invoker
set search_path = public, pg_temp
as $$
declare
  inserted_player_id uuid;
  expected_level integer;
begin
  if p_level_number < 1 or p_moves < 0 or p_reward < 1 or p_reward > 1000 then
    raise exception 'Invalid level reward parameters';
  end if;

  select current_level
    into expected_level
    from public.player_progress
   where player_id = p_player_id
   for update;

  if not found then
    raise exception 'Player progress not found';
  end if;

  if p_level_number <> expected_level then
    return false;
  end if;

  insert into public.level_completions (player_id, level_number, moves, reward_coins)
  values (p_player_id, p_level_number, p_moves, p_reward)
  on conflict (player_id, level_number) do nothing
  returning player_id into inserted_player_id;

  if inserted_player_id is null then
    return false;
  end if;

  update public.player_progress
     set current_level = current_level + 1,
         best_level = greatest(best_level, p_level_number),
         aqua_coins = aqua_coins + p_reward,
         updated_at = now()
   where player_id = p_player_id;

  insert into public.coin_ledger (player_id, amount, reason, idempotency_key, metadata)
  values (
    p_player_id,
    p_reward,
    'level_completion',
    'level:' || p_level_number::text,
    jsonb_build_object('level', p_level_number, 'moves', p_moves)
  );

  return true;
end;
$$;

revoke all on function public.award_aquariva_level(uuid, integer, integer, integer) from public, anon, authenticated;
grant execute on function public.award_aquariva_level(uuid, integer, integer, integer) to service_role;
