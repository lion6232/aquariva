create or replace function public.get_aquariva_inventory(p_player_id uuid)
returns jsonb language plpgsql set search_path to 'public','pg_temp' as $$
declare hint_count integer; extra_count integer; active_count integer; small_count integer; balance bigint;
begin
 select aqua_coins into balance from public.player_progress where player_id=p_player_id;
 if not found then raise exception 'Player progress not found'; end if;
 select coalesce(max(quantity) filter(where item_key='hint'),0),
        coalesce(max(quantity) filter(where item_key='extra_tube'),0),
        coalesce(max(quantity) filter(where item_key='active_extra_tube'),0),
        coalesce(max(quantity) filter(where item_key='small_tube'),0)
 into hint_count,extra_count,active_count,small_count from public.player_inventory where player_id=p_player_id;
 return jsonb_build_object('hints',hint_count,'extra_tubes',extra_count,'active_extra_tubes',active_count,'small_tubes',small_count,'aqua_coins',balance);
end; $$;

create or replace function public.purchase_aquariva_item(p_player_id uuid,p_sku text,p_request_id uuid)
returns jsonb language plpgsql set search_path to 'public','pg_temp' as $$
declare cost_amount integer; item_quantity integer; item_name text; balance bigint; key_text text;
begin
 if p_request_id is null then raise exception 'Request ID is required'; end if;
 if p_sku='hint_1' then cost_amount:=30; item_quantity:=1; item_name:='hint';
 elsif p_sku='hint_5' then cost_amount:=125; item_quantity:=5; item_name:='hint';
 elsif p_sku='hint_10' then cost_amount:=225; item_quantity:=10; item_name:='hint';
 elsif p_sku='extra_tube_1' then cost_amount:=100; item_quantity:=1; item_name:='extra_tube';
 elsif p_sku='small_tube_1' then cost_amount:=25; item_quantity:=1; item_name:='small_tube';
 else raise exception 'Unknown shop item'; end if;
 key_text:=p_player_id::text||':shop:'||p_request_id::text;
 perform 1 from public.player_progress where player_id=p_player_id for update;
 if not found then raise exception 'Player progress not found'; end if;
 if exists(select 1 from public.coin_ledger where idempotency_key=key_text) then
   return jsonb_build_object('purchased',false,'duplicate',true,'inventory',public.get_aquariva_inventory(p_player_id));
 end if;
 select aqua_coins into balance from public.player_progress where player_id=p_player_id;
 if balance<cost_amount then raise exception 'Insufficient Aqua Coins'; end if;
 update public.player_progress set aqua_coins=aqua_coins-cost_amount,updated_at=now() where player_id=p_player_id;
 insert into public.player_inventory(player_id,item_key,quantity,updated_at) values(p_player_id,item_name,item_quantity,now())
 on conflict(player_id,item_key) do update set quantity=public.player_inventory.quantity+excluded.quantity,updated_at=now();
 insert into public.coin_ledger(player_id,amount,reason,idempotency_key,metadata)
 values(p_player_id,-cost_amount,'shop_purchase',key_text,jsonb_build_object('sku',p_sku,'quantity',item_quantity));
 return jsonb_build_object('purchased',true,'duplicate',false,'inventory',public.get_aquariva_inventory(p_player_id));
end; $$;
