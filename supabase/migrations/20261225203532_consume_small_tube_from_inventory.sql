create or replace function public.consume_aquariva_small_tube(p_player_id uuid)
returns jsonb language plpgsql set search_path to 'public','pg_temp' as $$
declare remaining integer;
begin
 perform 1 from public.player_progress where player_id=p_player_id for update;
 if not found then raise exception 'Player progress not found'; end if;
 update public.player_inventory set quantity=quantity-1,updated_at=now()
 where player_id=p_player_id and item_key='small_tube' and quantity>0 returning quantity into remaining;
 if remaining is null then raise exception 'No small tubes available'; end if;
 return public.get_aquariva_inventory(p_player_id);
end; $$;
revoke all on function public.consume_aquariva_small_tube(uuid) from public,anon,authenticated;
grant execute on function public.consume_aquariva_small_tube(uuid) to service_role;
