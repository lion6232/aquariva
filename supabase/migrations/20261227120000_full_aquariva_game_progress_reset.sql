-- Full AquaRiva game-progress reset with safe wallet and payment boundaries.
create or replace function public.reset_aquariva_progress(p_player_id uuid)
returns jsonb
language plpgsql
security invoker
set search_path = public, pg_temp
as $$
declare
  v_progress jsonb;
begin
  if p_player_id is null then raise exception 'Player id is required'; end if;
  perform 1 from public.player_progress where player_id=p_player_id for update;
  if not found then raise exception 'Player progress not found'; end if;

  delete from public.game_sessions where player_id=p_player_id;
  delete from public.level_completions where player_id=p_player_id;
  delete from public.achievement_claims where player_id=p_player_id;
  delete from public.mission_claims where player_id=p_player_id;
  delete from public.daily_reward_claims where player_id=p_player_id;
  delete from public.aquariva_chests where player_id=p_player_id;
  delete from public.player_inventory where player_id=p_player_id;

  delete from public.coin_ledger
   where player_id=p_player_id
     and reason in ('level_completion','achievement_reward','chest_reward','daily_reward','mission_reward');

  update public.player_progress
     set current_level=1,best_level=0,aqua_coins=0,stars_balance=0,
         next_chest_level=4,chest_drop_count=0,updated_at=now()
   where player_id=p_player_id
   returning jsonb_build_object('current_level',current_level,'best_level',best_level,
     'aqua_coins',aqua_coins,'stars_balance',stars_balance,
     'next_chest_level',next_chest_level,'chest_drop_count',chest_drop_count)
   into v_progress;
  return jsonb_build_object('reset',true,'progress',v_progress);
end;
$$;
revoke all on function public.reset_aquariva_progress(uuid) from public,anon,authenticated;
grant execute on function public.reset_aquariva_progress(uuid) to service_role;
