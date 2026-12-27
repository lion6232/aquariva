alter table public.players add column if not exists vip_expires_at timestamptz;
create table if not exists public.vip_orders (
 id uuid primary key default gen_random_uuid(),
 player_id uuid not null references public.players(id) on delete cascade,
 telegram_id bigint not null check (telegram_id > 0),
 sku text not null check (sku in ('vip_7d','vip_30d')),
 amount integer not null check (amount in (30,100)),
 currency text not null default 'XTR' check (currency='XTR'),
 invoice_payload text not null unique,
 status text not null default 'pending' check (status in ('pending','paid','expired')),
 telegram_payment_charge_id text unique,
 created_at timestamptz not null default now(),
 expires_at timestamptz not null default (now()+interval '30 minutes'),
 paid_at timestamptz,
 check ((sku='vip_7d' and amount=30) or (sku='vip_30d' and amount=100)),
 check ((status='paid')=(telegram_payment_charge_id is not null))
);
create index if not exists vip_orders_player_created_idx on public.vip_orders(player_id,created_at desc);
create index if not exists vip_orders_pending_idx on public.vip_orders(invoice_payload,expires_at) where status='pending';
alter table public.vip_orders enable row level security;
revoke all on public.vip_orders from anon, authenticated;
grant all on public.vip_orders to service_role;
revoke all on public.players from anon, authenticated;
grant all on public.players to service_role;
create or replace function public.activate_aquariva_vip_payment(
 p_payload text,p_telegram_id bigint,p_currency text,p_total_amount integer,p_charge_id text
) returns jsonb
language plpgsql
security invoker
set search_path=public,pg_temp
as $$
declare o public.vip_orders%rowtype; new_expiry timestamptz;
begin
 if p_currency<>'XTR' or p_total_amount not in (30,100) or length(coalesce(p_charge_id,''))<5 then
  raise exception 'Invalid Telegram payment data';
 end if;
 select * into o from public.vip_orders where invoice_payload=p_payload for update;
 if not found or o.telegram_id<>p_telegram_id or o.currency<>p_currency or o.amount<>p_total_amount then
  raise exception 'VIP order does not match payment';
 end if;
 if o.status='paid' then
  if o.telegram_payment_charge_id=p_charge_id then
   select vip_expires_at into new_expiry from public.players where id=o.player_id;
   return jsonb_build_object('ok',true,'alreadyProcessed',true,'vipExpiresAt',new_expiry);
  end if;
  raise exception 'VIP order already paid';
 end if;
 if o.status<>'pending' or o.expires_at<=now() then
  update public.vip_orders set status='expired' where id=o.id and status='pending';
  raise exception 'VIP order expired';
 end if;
 update public.players
 set vip_expires_at=greatest(coalesce(vip_expires_at,now()),now())+
   case when o.sku='vip_7d' then interval '7 days' else interval '30 days' end,
   updated_at=now()
 where id=o.player_id returning vip_expires_at into new_expiry;
 update public.vip_orders
 set status='paid',telegram_payment_charge_id=p_charge_id,paid_at=now()
 where id=o.id;
 return jsonb_build_object('ok',true,'alreadyProcessed',false,'vipExpiresAt',new_expiry);
end;
$$;
revoke all on function public.activate_aquariva_vip_payment(text,bigint,text,integer,text) from public,anon,authenticated;
grant execute on function public.activate_aquariva_vip_payment(text,bigint,text,integer,text) to service_role;
