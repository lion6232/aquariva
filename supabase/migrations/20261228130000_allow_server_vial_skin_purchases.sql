-- Allow the five purchasable vial skins in the server-authoritative cosmetic economy.
-- Prices are fixed here and must match the client catalogue.
create or replace function public.purchase_aquariva_cosmetic(p_player_id uuid,p_item_key text,p_cost integer,p_request_id text)
returns jsonb language plpgsql set search_path to 'public','pg_temp' as $$
declare
 v_key text;
 v_balance bigint;
 expected_cost integer;
 slot_number integer;
 background_number integer;
 vial_number integer;
begin
 if p_item_key is null or p_cost is null or p_request_id is null or p_request_id !~ '^[0-9a-f-]{36}$' then
  raise exception 'Invalid cosmetic purchase';
 end if;

 if p_item_key ~ '^cosmetic_chest_slot_[3-9]$' then
  slot_number:=substring(p_item_key from '([3-9])$')::integer;
  expected_cost:=100*(2^(slot_number-3))::integer;
 elsif p_item_key ~ '^cosmetic_background_0[1-8]$' then
  background_number:=substring(p_item_key from '([0-9]{2})$')::integer;
  expected_cost:=400+200*background_number;
 elsif p_item_key ~ '^cosmetic_vial_0[1-5]$' then
  vial_number:=substring(p_item_key from '([0-9]{2})$')::integer;
  expected_cost:=case vial_number
   when 1 then 600
   when 2 then 800
   when 3 then 1000
   when 4 then 1200
   when 5 then 1400
  end;
 elsif p_item_key ~ '^cosmetic_(theme|skin|avatar)_[a-z0-9_]{1,48}$' then
  expected_cost:=150;
 else
  raise exception 'Unknown cosmetic item';
 end if;

 if p_cost<>expected_cost then raise exception 'Invalid cosmetic price'; end if;

 v_key:=p_player_id::text||':cosmetic:'||p_request_id;
 perform 1 from public.player_progress where player_id=p_player_id for update;
 if not found then raise exception 'Player progress not found'; end if;

 if exists(select 1 from public.coin_ledger where idempotency_key=v_key) then
  select aqua_coins into v_balance from public.player_progress where player_id=p_player_id;
  return jsonb_build_object('purchased',false,'duplicate',true,'aqua_coins',v_balance);
 end if;

 if exists(select 1 from public.player_inventory where player_id=p_player_id and item_key=p_item_key and quantity>0) then
  raise exception 'Item already owned';
 end if;

 select aqua_coins into v_balance from public.player_progress where player_id=p_player_id;
 if v_balance<p_cost then raise exception 'Insufficient Aqua Coins'; end if;

 update public.player_progress
 set aqua_coins=aqua_coins-p_cost,updated_at=now()
 where player_id=p_player_id
 returning aqua_coins into v_balance;

 insert into public.player_inventory(player_id,item_key,quantity,updated_at)
 values(p_player_id,p_item_key,1,now())
 on conflict(player_id,item_key) do update set quantity=1,updated_at=now();

 insert into public.coin_ledger(player_id,amount,reason,idempotency_key,metadata)
 values(p_player_id,-p_cost,'cosmetic_purchase',v_key,jsonb_build_object('item_key',p_item_key));

 return jsonb_build_object('purchased',true,'duplicate',false,'aqua_coins',v_balance);
end; $$;

revoke all on function public.purchase_aquariva_cosmetic(uuid,text,integer,text) from public,anon,authenticated;
grant execute on function public.purchase_aquariva_cosmetic(uuid,text,integer,text) to service_role;
