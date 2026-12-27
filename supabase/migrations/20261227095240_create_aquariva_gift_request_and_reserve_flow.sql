create table if not exists private.aquariva_gift_requests (
 id uuid primary key default gen_random_uuid(),
 player_id uuid not null references public.players(id) on delete restrict,
 request_id uuid not null,
 stars_amount integer not null check (stars_amount >= 50),
 amount_usd numeric(14,6) not null check (amount_usd > 0),
 status text not null default 'pending' check (status in ('pending','approved','sent','rejected','cancelled')),
 admin_note text,
 payout_reference text,
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 resolved_at timestamptz,
 sent_at timestamptz,
 unique(player_id,request_id)
);
create index if not exists aquariva_gift_requests_status_created_idx on private.aquariva_gift_requests(status,created_at);
create index if not exists aquariva_gift_requests_player_created_idx on private.aquariva_gift_requests(player_id,created_at desc);
create table if not exists private.aquariva_gift_reserve_holds (
 id uuid primary key default gen_random_uuid(),
 gift_request_id uuid not null unique references private.aquariva_gift_requests(id) on delete restrict,
 amount_usd numeric(14,6) not null check (amount_usd > 0),
 status text not null default 'held' check (status in ('held','released','consumed')),
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now()
);
create index if not exists aquariva_gift_reserve_holds_active_idx on private.aquariva_gift_reserve_holds(status) where status='held';
create table if not exists private.aquariva_star_redemption_ledger (
 id uuid primary key default gen_random_uuid(),
 gift_request_id uuid not null references private.aquariva_gift_requests(id) on delete restrict,
 player_id uuid not null references public.players(id) on delete restrict,
 direction text not null check (direction in ('debit','credit')),
 amount_stars integer not null check (amount_stars > 0),
 reference_key text not null unique,
 created_at timestamptz not null default now()
);
alter table private.aquariva_gift_requests enable row level security;
alter table private.aquariva_gift_requests force row level security;
alter table private.aquariva_gift_reserve_holds enable row level security;
alter table private.aquariva_gift_reserve_holds force row level security;
alter table private.aquariva_star_redemption_ledger enable row level security;
alter table private.aquariva_star_redemption_ledger force row level security;
revoke all on private.aquariva_gift_requests,private.aquariva_gift_reserve_holds,private.aquariva_star_redemption_ledger from public,anon,authenticated;
grant select,insert,update on private.aquariva_gift_requests,private.aquariva_gift_reserve_holds,private.aquariva_star_redemption_ledger to service_role;

create or replace view private.aquariva_gift_reserve_status with (security_invoker=true) as
select
 coalesce((select sum(case when direction='credit' then amount_usd else -amount_usd end) from private.aquariva_gift_reserve_ledger),0)::numeric(14,6) as reserve_usd,
 coalesce((select sum(amount_usd) from private.aquariva_gift_reserve_holds where status='held'),0)::numeric(14,6) as held_usd,
 (coalesce((select sum(case when direction='credit' then amount_usd else -amount_usd end) from private.aquariva_gift_reserve_ledger),0)
  - coalesce((select sum(amount_usd) from private.aquariva_gift_reserve_holds where status='held'),0))::numeric(14,6) as available_usd;

create or replace function public.create_aquariva_gift_request(p_player_id uuid,p_request_id uuid,p_stars_amount integer)
returns jsonb language plpgsql security definer set search_path to 'public','private','pg_temp'
as $function$
declare v_settings private.aquariva_finance_settings%rowtype; v_existing private.aquariva_gift_requests%rowtype;
 v_balance bigint; v_total_stars numeric; v_reserve numeric; v_held numeric; v_amount_usd numeric(14,6);
 v_required numeric(14,6); v_request private.aquariva_gift_requests%rowtype;
begin
 if p_player_id is null or p_request_id is null or p_stars_amount is null then raise exception 'Invalid gift request'; end if;
 select * into strict v_settings from private.aquariva_finance_settings where singleton=true for update;
 select * into v_existing from private.aquariva_gift_requests where player_id=p_player_id and request_id=p_request_id;
 if found then return jsonb_build_object('request_id',v_existing.id,'stars_amount',v_existing.stars_amount,'amount_usd',v_existing.amount_usd,'status',v_existing.status,'duplicate',true); end if;
 if p_stars_amount < v_settings.payout_threshold_aqua_stars then raise exception 'Minimum gift request is % Aqua Stars',v_settings.payout_threshold_aqua_stars; end if;
 select stars_balance into v_balance from public.player_progress where player_id=p_player_id for update;
 if not found then raise exception 'Player progress not found'; end if;
 if v_balance < p_stars_amount then raise exception 'Insufficient Aqua Stars'; end if;
 v_amount_usd := round(p_stars_amount * v_settings.aqua_star_usd_value,6);
 select coalesce(sum(stars_balance),0)-p_stars_amount into v_total_stars from public.player_progress;
 select coalesce(sum(case when direction='credit' then amount_usd else -amount_usd end),0) into v_reserve from private.aquariva_gift_reserve_ledger;
 select coalesce(sum(amount_usd),0) into v_held from private.aquariva_gift_reserve_holds where status='held';
 v_required := round(greatest(0,v_total_stars)*v_settings.aqua_star_usd_value*v_settings.reserve_coverage_target+v_amount_usd,6);
 if v_reserve-v_held < v_required then raise exception 'Gift reserve coverage is insufficient'; end if;
 update public.player_progress set stars_balance=stars_balance-p_stars_amount,updated_at=now() where player_id=p_player_id;
 insert into private.aquariva_gift_requests(player_id,request_id,stars_amount,amount_usd)
 values(p_player_id,p_request_id,p_stars_amount,v_amount_usd) returning * into v_request;
 insert into private.aquariva_gift_reserve_holds(gift_request_id,amount_usd) values(v_request.id,v_amount_usd);
 insert into private.aquariva_star_redemption_ledger(gift_request_id,player_id,direction,amount_stars,reference_key)
 values(v_request.id,p_player_id,'debit',p_stars_amount,'gift_request_debit:'||v_request.id::text);
 return jsonb_build_object('request_id',v_request.id,'stars_amount',v_request.stars_amount,'amount_usd',v_request.amount_usd,'status',v_request.status,'duplicate',false);
end;
$function$;

create or replace function public.cancel_aquariva_gift_request(p_player_id uuid,p_request_id uuid)
returns jsonb language plpgsql security definer set search_path to 'public','private','pg_temp'
as $function$
declare v_request private.aquariva_gift_requests%rowtype;
begin
 perform 1 from private.aquariva_finance_settings where singleton=true for update;
 select * into v_request from private.aquariva_gift_requests where id=p_request_id and player_id=p_player_id for update;
 if not found then raise exception 'Gift request not found'; end if;
 if v_request.status='cancelled' then return jsonb_build_object('status','cancelled','duplicate',true); end if;
 if v_request.status<>'pending' then raise exception 'Only pending gift requests can be cancelled'; end if;
 update public.player_progress set stars_balance=stars_balance+v_request.stars_amount,updated_at=now() where player_id=p_player_id;
 insert into private.aquariva_star_redemption_ledger(gift_request_id,player_id,direction,amount_stars,reference_key)
 values(v_request.id,p_player_id,'credit',v_request.stars_amount,'gift_request_cancel_refund:'||v_request.id::text) on conflict(reference_key) do nothing;
 update private.aquariva_gift_reserve_holds set status='released',updated_at=now() where gift_request_id=v_request.id and status='held';
 update private.aquariva_gift_requests set status='cancelled',updated_at=now(),resolved_at=now() where id=v_request.id;
 return jsonb_build_object('status','cancelled','duplicate',false);
end;
$function$;

create or replace function public.manage_aquariva_gift_request(p_request_id uuid,p_action text,p_payout_reference text default null,p_admin_note text default null)
returns jsonb language plpgsql security definer set search_path to 'public','private','pg_temp'
as $function$
declare v_request private.aquariva_gift_requests%rowtype;
begin
 perform 1 from private.aquariva_finance_settings where singleton=true for update;
 select * into v_request from private.aquariva_gift_requests where id=p_request_id for update;
 if not found then raise exception 'Gift request not found'; end if;
 if p_action='approve' then
  if v_request.status<>'pending' then raise exception 'Only pending requests can be approved'; end if;
  update private.aquariva_gift_requests set status='approved',admin_note=p_admin_note,updated_at=now() where id=p_request_id;
 elsif p_action='reject' then
  if v_request.status not in ('pending','approved') then raise exception 'Request cannot be rejected in current status'; end if;
  update public.player_progress set stars_balance=stars_balance+v_request.stars_amount,updated_at=now() where player_id=v_request.player_id;
  insert into private.aquariva_star_redemption_ledger(gift_request_id,player_id,direction,amount_stars,reference_key)
  values(v_request.id,v_request.player_id,'credit',v_request.stars_amount,'gift_request_reject_refund:'||v_request.id::text) on conflict(reference_key) do nothing;
  update private.aquariva_gift_reserve_holds set status='released',updated_at=now() where gift_request_id=p_request_id and status='held';
  update private.aquariva_gift_requests set status='rejected',admin_note=p_admin_note,updated_at=now(),resolved_at=now() where id=p_request_id;
 elsif p_action='sent' then
  if v_request.status<>'approved' then raise exception 'Only approved requests can be marked sent'; end if;
  if nullif(trim(p_payout_reference),'') is null then raise exception 'Payout reference is required'; end if;
  if not exists(select 1 from private.aquariva_gift_reserve_holds where gift_request_id=p_request_id and status='held') then raise exception 'Gift reserve hold not found'; end if;
  insert into private.aquariva_gift_reserve_ledger(direction,amount_usd,reason,reference_key,metadata)
  values('debit',v_request.amount_usd,'gift_purchase','gift_request:'||p_request_id::text,
   jsonb_build_object('gift_request_id',p_request_id,'player_id',v_request.player_id,'stars_amount',v_request.stars_amount,'payout_reference',p_payout_reference));
  update private.aquariva_gift_reserve_holds set status='consumed',updated_at=now() where gift_request_id=p_request_id;
  update private.aquariva_gift_requests set status='sent',payout_reference=p_payout_reference,admin_note=p_admin_note,updated_at=now(),sent_at=now(),resolved_at=now() where id=p_request_id;
 else
  raise exception 'Unsupported gift request action';
 end if;
 return jsonb_build_object('request_id',p_request_id,'status',(select status from private.aquariva_gift_requests where id=p_request_id));
end;
$function$;

revoke all on function public.create_aquariva_gift_request(uuid,uuid,integer) from public,anon,authenticated;
revoke all on function public.cancel_aquariva_gift_request(uuid,uuid) from public,anon,authenticated;
revoke all on function public.manage_aquariva_gift_request(uuid,text,text,text) from public,anon,authenticated;
grant execute on function public.create_aquariva_gift_request(uuid,uuid,integer) to service_role;
grant execute on function public.cancel_aquariva_gift_request(uuid,uuid) to service_role;
grant execute on function public.manage_aquariva_gift_request(uuid,text,text,text) to service_role;
create index if not exists star_ledger_player_id_idx on public.star_ledger(player_id);
