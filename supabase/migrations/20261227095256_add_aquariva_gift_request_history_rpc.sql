create or replace function public.get_aquariva_gift_requests(p_player_id uuid)
returns jsonb language sql security definer set search_path to 'public','private','pg_temp'
as $function$
 select coalesce(jsonb_agg(jsonb_build_object(
   'request_id',r.id,'stars_amount',r.stars_amount,'amount_usd',r.amount_usd,
   'status',r.status,'payout_reference',r.payout_reference,'admin_note',r.admin_note,
   'created_at',r.created_at,'updated_at',r.updated_at
 ) order by r.created_at desc),'[]'::jsonb)
 from private.aquariva_gift_requests r where r.player_id=p_player_id;
$function$;
revoke all on function public.get_aquariva_gift_requests(uuid) from public,anon,authenticated;
grant execute on function public.get_aquariva_gift_requests(uuid) to service_role;
