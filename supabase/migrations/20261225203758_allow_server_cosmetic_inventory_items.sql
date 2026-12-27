alter table public.player_inventory drop constraint player_inventory_item_key_check;
alter table public.player_inventory add constraint player_inventory_item_key_check
check (item_key = any(array['hint','extra_tube','active_extra_tube','small_tube']::text[]) or item_key ~ '^cosmetic_[a-z0-9_]{1,48}$');
