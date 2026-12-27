ALTER TABLE public.aquariva_chests DROP CONSTRAINT IF EXISTS aquariva_chests_status_check;
ALTER TABLE public.aquariva_chests ADD CONSTRAINT aquariva_chests_status_check
 CHECK (status = ANY (ARRAY['stored','opening','claimed','burned','pending']::text[]));

CREATE UNIQUE INDEX IF NOT EXISTS aquariva_one_pending_chest_per_player
 ON public.aquariva_chests(player_id) WHERE status='pending';

CREATE OR REPLACE FUNCTION public.award_aquariva_chest_drop(p_player_id uuid, p_completed_level integer)
RETURNS jsonb LANGUAGE plpgsql SET search_path TO 'public','pg_temp' AS $$
DECLARE
 v_next integer; v_count integer; v_type text; v_id uuid; v_delay integer;
 v_roll integer; v_reward_roll integer; v_reward_coins integer:=0; v_reward_stars integer:=0;
 v_capacity integer; v_occupied integer; v_status text; v_slot_max integer;
 v_balance bigint; v_slot_price integer; v_pending_id uuid;
BEGIN
 SELECT next_chest_level,chest_drop_count INTO v_next,v_count
 FROM public.player_progress WHERE player_id=p_player_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Player progress not found'; END IF;
 IF p_completed_level IS NULL OR p_completed_level<1 OR p_completed_level>10000 THEN
  RAISE EXCEPTION 'Invalid completed level';
 END IF;
 IF p_completed_level<v_next THEN RETURN NULL; END IF;

 SELECT id INTO v_pending_id FROM public.aquariva_chests
 WHERE player_id=p_player_id AND status='pending' LIMIT 1;
 IF v_pending_id IS NOT NULL THEN RETURN NULL; END IF;

 v_count:=v_count+1;
 IF v_count=1 THEN v_type:='wood';
 ELSE
  v_roll:=floor(random()*10000)::integer;
  v_type:=CASE WHEN v_roll<7000 THEN 'wood' WHEN v_roll<9500 THEN 'mythic' ELSE 'legendary' END;
 END IF;

 SELECT coalesce(max(substring(item_key from '^cosmetic_chest_slot_([0-9]+)$')::integer),2)
 INTO v_slot_max FROM public.player_inventory
 WHERE player_id=p_player_id AND quantity>0 AND item_key~'^cosmetic_chest_slot_[0-9]+$';
 v_capacity:=least(9,greatest(2,coalesce(v_slot_max,2)));
 SELECT count(*) INTO v_occupied FROM public.aquariva_chests
 WHERE player_id=p_player_id AND status IN ('stored','opening');

 v_slot_price:=CASE WHEN v_capacity<9 THEN (100::bigint * power(2::numeric,v_capacity-2))::integer ELSE NULL END;
 SELECT aqua_coins INTO v_balance FROM public.player_progress WHERE player_id=p_player_id;

 IF v_occupied<v_capacity THEN v_status:='stored';
 ELSIF v_capacity<9 AND v_balance>=v_slot_price THEN v_status:='pending';
 ELSE v_status:='burned';
 END IF;

 IF v_status<>'burned' THEN
  v_reward_roll:=floor(random()*10000)::integer;
  IF v_type='wood' THEN
   IF v_reward_roll<5000 THEN v_reward_coins:=10+floor(random()*11)::integer;
   ELSIF v_reward_roll<8000 THEN v_reward_coins:=21+floor(random()*10)::integer;
   ELSIF v_reward_roll<9800 THEN v_reward_coins:=31+floor(random()*10)::integer;
   ELSE v_reward_stars:=1; END IF;
  ELSIF v_type='mythic' THEN
   IF v_reward_roll<4000 THEN v_reward_coins:=35+floor(random()*16)::integer;
   ELSIF v_reward_roll<7500 THEN v_reward_coins:=51+floor(random()*20)::integer;
   ELSIF v_reward_roll<9500 THEN v_reward_coins:=71+floor(random()*20)::integer;
   ELSIF v_reward_roll<9900 THEN v_reward_stars:=1;
   ELSIF v_reward_roll<9975 THEN v_reward_stars:=2;
   ELSE v_reward_stars:=3; END IF;
  ELSE
   IF v_reward_roll<3500 THEN v_reward_coins:=70+floor(random()*21)::integer;
   ELSIF v_reward_roll<6500 THEN v_reward_coins:=91+floor(random()*20)::integer;
   ELSIF v_reward_roll<8500 THEN v_reward_coins:=111+floor(random()*20)::integer;
   ELSIF v_reward_roll<9500 THEN v_reward_coins:=131+floor(random()*20)::integer;
   ELSIF v_reward_roll<9750 THEN v_reward_stars:=1;
   ELSIF v_reward_roll<9875 THEN v_reward_stars:=3;
   ELSIF v_reward_roll<9975 THEN v_reward_stars:=5;
   ELSE v_reward_stars:=10; END IF;
  END IF;
 END IF;

 INSERT INTO public.aquariva_chests(player_id,chest_type,status,reward_coins,reward_stars)
 VALUES(p_player_id,v_type,v_status,v_reward_coins,v_reward_stars) RETURNING id INTO v_id;

 v_delay:=6+floor(random()*5)::integer;
 UPDATE public.player_progress SET chest_drop_count=v_count,
  next_chest_level=least(10000,p_completed_level+v_delay),updated_at=now()
 WHERE player_id=p_player_id;

 RETURN jsonb_build_object('id',v_id,'chest_type',v_type,'status',v_status,
  'pending',v_status='pending','burned',v_status='burned',
  'capacity',v_capacity,'occupied',CASE WHEN v_status='stored' THEN v_occupied+1 ELSE v_occupied END,
  'slotPrice',CASE WHEN v_status='pending' THEN v_slot_price ELSE NULL END,
  'next_chest_level',least(10000,p_completed_level+v_delay));
END; $$;

CREATE OR REPLACE FUNCTION public.resolve_aquariva_pending_chest(
 p_player_id uuid,p_chest_id uuid,p_decision text,p_request_id uuid
) RETURNS jsonb LANGUAGE plpgsql SET search_path TO 'public','pg_temp' AS $$
DECLARE
 v_chest public.aquariva_chests%rowtype; v_slots integer; v_price integer;
 v_balance bigint; v_key text; v_new_slot integer; v_occupied integer;
BEGIN
 IF p_decision NOT IN ('buy_slot','discard') OR p_request_id IS NULL THEN
  RAISE EXCEPTION 'Invalid pending chest decision';
 END IF;
 v_key:=p_player_id::text||':chest-slot:'||p_request_id::text;
 PERFORM 1 FROM public.player_progress WHERE player_id=p_player_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Player progress not found'; END IF;

 SELECT * INTO v_chest FROM public.aquariva_chests
 WHERE id=p_chest_id AND player_id=p_player_id AND status='pending' FOR UPDATE;
 IF NOT FOUND THEN
  IF EXISTS(SELECT 1 FROM public.coin_ledger WHERE idempotency_key=v_key) THEN
   SELECT aqua_coins INTO v_balance FROM public.player_progress WHERE player_id=p_player_id;
   RETURN jsonb_build_object('resolved',true,'duplicate',true,'burned',false,'aqua_coins',v_balance);
  END IF;
  RAISE EXCEPTION 'Pending chest not found';
 END IF;

 IF p_decision='discard' THEN
  UPDATE public.aquariva_chests SET status='burned' WHERE id=v_chest.id;
  RETURN jsonb_build_object('resolved',true,'duplicate',false,'burned',true);
 END IF;

 SELECT coalesce(max(substring(item_key from '^cosmetic_chest_slot_([0-9]+)$')::integer),2)
 INTO v_slots FROM public.player_inventory
 WHERE player_id=p_player_id AND quantity>0 AND item_key~'^cosmetic_chest_slot_[0-9]+$';
 v_slots:=greatest(2,v_slots);
 IF v_slots>=9 THEN RAISE EXCEPTION 'Maximum chest storage reached'; END IF;
 v_price:=(100::bigint*power(2::numeric,v_slots-2))::integer;
 SELECT aqua_coins INTO v_balance FROM public.player_progress WHERE player_id=p_player_id;
 IF v_balance<v_price THEN RAISE EXCEPTION 'Insufficient Aqua Coins'; END IF;

 v_new_slot:=v_slots+1;
 UPDATE public.player_progress SET aqua_coins=aqua_coins-v_price,updated_at=now()
 WHERE player_id=p_player_id RETURNING aqua_coins INTO v_balance;
 INSERT INTO public.player_inventory(player_id,item_key,quantity,updated_at)
 VALUES(p_player_id,'cosmetic_chest_slot_'||v_new_slot,1,now())
 ON CONFLICT(player_id,item_key) DO UPDATE SET quantity=1,updated_at=now();
 INSERT INTO public.coin_ledger(player_id,amount,reason,idempotency_key,metadata)
 VALUES(p_player_id,-v_price,'chest_slot_purchase',v_key,
  jsonb_build_object('slot',v_new_slot,'chest_id',v_chest.id));

 UPDATE public.aquariva_chests SET status='stored' WHERE id=v_chest.id;
 SELECT count(*) INTO v_occupied FROM public.aquariva_chests
 WHERE player_id=p_player_id AND status IN ('stored','opening');
 RETURN jsonb_build_object('resolved',true,'duplicate',false,'burned',false,
  'slot',v_new_slot,'slotPrice',v_price,'occupied',v_occupied,'capacity',v_new_slot,'aqua_coins',v_balance);
END; $$;

CREATE OR REPLACE FUNCTION public.purchase_aquariva_cosmetic(
 p_player_id uuid,p_item_key text,p_cost integer,p_request_id text
) RETURNS jsonb LANGUAGE plpgsql SET search_path TO 'public','pg_temp' AS $$
DECLARE v_key text; v_balance bigint; v_cost integer; v_slot integer;
BEGIN
 IF p_item_key IS NULL OR p_request_id IS NULL OR p_request_id !~ '^[0-9a-f-]{36}$' THEN
  RAISE EXCEPTION 'Invalid cosmetic purchase';
 END IF;
 IF p_item_key~'^cosmetic_chest_slot_[3-9]$' THEN
  v_slot:=substring(p_item_key from '([3-9])$')::integer;
  v_cost:=(100::bigint*power(2::numeric,v_slot-3))::integer;
 ELSIF p_item_key~'^cosmetic_(theme|skin|avatar)_[a-z0-9_]{1,48}$' THEN
  v_cost:=150;
 ELSE RAISE EXCEPTION 'Unknown cosmetic item'; END IF;

 v_key:=p_player_id::text||':cosmetic:'||p_request_id;
 PERFORM 1 FROM public.player_progress WHERE player_id=p_player_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Player progress not found'; END IF;
 IF EXISTS(SELECT 1 FROM public.coin_ledger WHERE idempotency_key=v_key) THEN
  SELECT aqua_coins INTO v_balance FROM public.player_progress WHERE player_id=p_player_id;
  RETURN jsonb_build_object('purchased',false,'duplicate',true,'cost',v_cost,'aqua_coins',v_balance);
 END IF;
 IF EXISTS(SELECT 1 FROM public.player_inventory WHERE player_id=p_player_id AND item_key=p_item_key AND quantity>0) THEN
  RAISE EXCEPTION 'Item already owned';
 END IF;
 SELECT aqua_coins INTO v_balance FROM public.player_progress WHERE player_id=p_player_id;
 IF v_balance<v_cost THEN RAISE EXCEPTION 'Insufficient Aqua Coins'; END IF;
 UPDATE public.player_progress SET aqua_coins=aqua_coins-v_cost,updated_at=now()
 WHERE player_id=p_player_id RETURNING aqua_coins INTO v_balance;
 INSERT INTO public.player_inventory(player_id,item_key,quantity,updated_at)
 VALUES(p_player_id,p_item_key,1,now())
 ON CONFLICT(player_id,item_key) DO UPDATE SET quantity=1,updated_at=now();
 INSERT INTO public.coin_ledger(player_id,amount,reason,idempotency_key,metadata)
 VALUES(p_player_id,-v_cost,'cosmetic_purchase',v_key,jsonb_build_object('item_key',p_item_key));
 RETURN jsonb_build_object('purchased',true,'duplicate',false,'cost',v_cost,'aqua_coins',v_balance);
END; $$;
