create table if not exists public.aquariva_chests (
 id uuid primary key default gen_random_uuid(),
 player_id uuid not null references public.players(id) on delete cascade,
 chest_type text not null check (chest_type in ('normal','mythic','legendary')),
 status text not null default 'stored' check (status in ('stored','opening','claimed')),
 opened_at timestamptz,
 ready_at timestamptz,
 reward_coins integer,
 created_at timestamptz not null default now(),
 claimed_at timestamptz
);
create index if not exists aquariva_chests_player_status_idx on public.aquariva_chests(player_id,status,created_at);
create unique index if not exists aquariva_one_open_chest_per_player on public.aquariva_chests(player_id) where status='opening';
alter table public.aquariva_chests enable row level security;
revoke all on public.aquariva_chests from anon, authenticated;

create or replace function public.spend_aquariva_coins(p_player_id uuid,p_amount integer,p_reason text,p_idempotency_key text)
returns jsonb language plpgsql set search_path to 'public','pg_temp' as $$
declare v_balance bigint; v_key text;
begin
 if p_player_id is null or p_amount is null or p_amount<1 or p_amount>100000 or p_reason is null or length(p_reason)>64 or p_idempotency_key is null or length(p_idempotency_key)>160 then raise exception 'Invalid spend parameters'; end if;
 v_key:=p_player_id::text||':spend:'||p_idempotency_key;
 perform 1 from public.player_progress where player_id=p_player_id for update;
 if not found then raise exception 'Player progress not found'; end if;
 if exists(select 1 from public.coin_ledger where idempotency_key=v_key) then
   select aqua_coins into v_balance from public.player_progress where player_id=p_player_id;
   return jsonb_build_object('spent',false,'duplicate',true,'aqua_coins',v_balance);
 end if;
 select aqua_coins into v_balance from public.player_progress where player_id=p_player_id;
 if v_balance<p_amount then raise exception 'Insufficient Aqua Coins'; end if;
 update public.player_progress set aqua_coins=aqua_coins-p_amount,updated_at=now() where player_id=p_player_id returning aqua_coins into v_balance;
 insert into public.coin_ledger(player_id,amount,reason,idempotency_key,metadata) values(p_player_id,-p_amount,p_reason,v_key,jsonb_build_object('reason',p_reason));
 return jsonb_build_object('spent',true,'duplicate',false,'aqua_coins',v_balance);
end; $$;

create or replace function public.create_aquariva_chest(p_player_id uuid,p_chest_type text)
returns uuid language plpgsql set search_path to 'public','pg_temp' as $$
declare v_id uuid;
begin
 if p_chest_type not in ('normal','mythic','legendary') then raise exception 'Invalid chest type'; end if;
 insert into public.aquariva_chests(player_id,chest_type) values(p_player_id,p_chest_type) returning id into v_id;
 return v_id;
end; $$;

create or replace function public.start_aquariva_chest(p_player_id uuid,p_chest_id uuid)
returns jsonb language plpgsql set search_path to 'public','pg_temp' as $$
declare v_chest public.aquariva_chests%rowtype; v_hours integer;
begin
 perform 1 from public.player_progress where player_id=p_player_id for update;
 if not found then raise exception 'Player progress not found'; end if;
 select * into v_chest from public.aquariva_chests where id=p_chest_id and player_id=p_player_id for update;
 if not found or v_chest.status<>'stored' then raise exception 'Chest is not available'; end if;
 if exists(select 1 from public.aquariva_chests where player_id=p_player_id and status='opening') then raise exception 'Another chest is already opening'; end if;
 v_hours:=case v_chest.chest_type when 'normal' then 1 when 'mythic' then 3 else 12 end;
 update public.aquariva_chests set status='opening',opened_at=now(),ready_at=now()+make_interval(hours=>v_hours) where id=p_chest_id;
 return jsonb_build_object('id',p_chest_id,'chest_type',v_chest.chest_type,'status','opening','ready_at',now()+make_interval(hours=>v_hours));
end; $$;

create or replace function public.claim_aquariva_chest(p_player_id uuid,p_chest_id uuid)
returns jsonb language plpgsql set search_path to 'public','pg_temp' as $$
declare v_chest public.aquariva_chests%rowtype; v_reward integer; v_balance bigint;
begin
 perform 1 from public.player_progress where player_id=p_player_id for update;
 if not found then raise exception 'Player progress not found'; end if;
 select * into v_chest from public.aquariva_chests where id=p_chest_id and player_id=p_player_id for update;
 if not found or v_chest.status<>'opening' then raise exception 'Chest is not opening'; end if;
 if v_chest.ready_at>now() then raise exception 'Chest is not ready'; end if;
 v_reward:=case v_chest.chest_type when 'normal' then 1+floor(random()*25)::integer when 'mythic' then 25+floor(random()*26)::integer else 50+floor(random()*51)::integer end;
 update public.aquariva_chests set status='claimed',reward_coins=v_reward,claimed_at=now() where id=p_chest_id;
 update public.player_progress set aqua_coins=aqua_coins+v_reward,updated_at=now() where player_id=p_player_id returning aqua_coins into v_balance;
 insert into public.coin_ledger(player_id,amount,reason,idempotency_key,metadata) values(p_player_id,v_reward,'chest_reward',p_player_id::text||':chest:'||p_chest_id::text,jsonb_build_object('chest_type',v_chest.chest_type,'chest_id',p_chest_id));
 return jsonb_build_object('claimed',true,'reward',v_reward,'aqua_coins',v_balance);
end; $$;

revoke all on function public.spend_aquariva_coins(uuid,integer,text,text) from public,anon,authenticated;
revoke all on function public.create_aquariva_chest(uuid,text) from public,anon,authenticated;
revoke all on function public.start_aquariva_chest(uuid,uuid) from public,anon,authenticated;
revoke all on function public.claim_aquariva_chest(uuid,uuid) from public,anon,authenticated;
grant execute on function public.spend_aquariva_coins(uuid,integer,text,text) to service_role;
grant execute on function public.create_aquariva_chest(uuid,text) to service_role;
grant execute on function public.start_aquariva_chest(uuid,uuid) to service_role;
grant execute on function public.claim_aquariva_chest(uuid,uuid) to service_role;
