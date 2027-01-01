CREATE OR REPLACE FUNCTION public.cancel_aquariva_rewarded_ad_session(p_player_id uuid, p_session_id uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY INVOKER
SET search_path = pg_catalog, private
AS $$
DECLARE v_rows integer;
BEGIN
 UPDATE private.aquariva_rewarded_ad_sessions
 SET status = 'expired'
 WHERE id = p_session_id AND player_id = p_player_id AND status = 'pending';
 GET DIAGNOSTICS v_rows = ROW_COUNT;
 RETURN v_rows > 0;
END;
$$;
REVOKE ALL ON FUNCTION public.cancel_aquariva_rewarded_ad_session(uuid, uuid) FROM PUBLIC, anon, authenticated;
GRANT USAGE ON SCHEMA private TO service_role;
GRANT UPDATE ON TABLE private.aquariva_rewarded_ad_sessions TO service_role;
GRANT EXECUTE ON FUNCTION public.cancel_aquariva_rewarded_ad_session(uuid, uuid) TO service_role;
