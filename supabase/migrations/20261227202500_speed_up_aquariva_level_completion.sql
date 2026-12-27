CREATE OR REPLACE FUNCTION public.complete_aquariva_level_fast(
  p_player_id uuid, p_level_number integer, p_moves integer, p_reward integer
)
RETURNS jsonb LANGUAGE plpgsql
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_awarded boolean;
  v_achievements jsonb := '[]'::jsonb;
  v_chest jsonb := NULL;
  v_progress jsonb;
BEGIN
  PERFORM 1 FROM public.player_progress WHERE player_id = p_player_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Player progress not found'; END IF;

  v_awarded := public.award_aquariva_level(p_player_id, p_level_number, p_moves, p_reward, false);
  IF v_awarded THEN
    UPDATE public.player_inventory SET quantity = 0, updated_at = now()
     WHERE player_id = p_player_id AND item_key = 'active_extra_tube' AND quantity > 0;
    v_achievements := public.award_aquariva_achievements(p_player_id);
    BEGIN
      v_chest := public.award_aquariva_chest_drop(p_player_id, p_level_number);
    EXCEPTION WHEN OTHERS THEN
      RAISE WARNING 'AquaRiva chest drop failed for player % level %: %', p_player_id, p_level_number, SQLERRM;
      v_chest := NULL;
    END;
  END IF;

  SELECT jsonb_build_object('current_level', current_level, 'best_level', best_level, 'aqua_coins', aqua_coins)
    INTO v_progress FROM public.player_progress WHERE player_id = p_player_id;
  RETURN jsonb_build_object(
    'awarded', v_awarded,
    'achievementAwards', COALESCE(v_achievements, '[]'::jsonb),
    'chestDrop', v_chest,
    'progress', v_progress
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.complete_aquariva_level_fast(uuid, integer, integer, integer) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.complete_aquariva_level_fast(uuid, integer, integer, integer) TO service_role;
