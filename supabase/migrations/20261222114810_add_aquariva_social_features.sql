alter table public.players
  add column if not exists referral_code text,
  add column if not exists referred_by uuid references public.players(id) on delete set null,
  add column if not exists referral_rewarded_at timestamptz;

update public.players
set referral_code = upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 10))
where referral_code is null;

alter table public.players alter column referral_code set default upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 10));
alter table public.players alter column referral_code set not null;
create unique index if not exists players_referral_code_uidx on public.players(referral_code);
create index if not exists players_referred_by_idx on public.players(referred_by) where referred_by is not null;

create or replace function public.award_aquariva_referral(p_referrer_id uuid, p_referred_id uuid)
returns boolean
language plpgsql
security definer
set search_path = public
as $$
declare
  v_linked uuid;
  v_reward integer := 100;
begin
  if p_referrer_id is null or p_referred_id is null or p_referrer_id = p_referred_id then
    return false;
  end if;

  update public.players
  set referred_by = p_referrer_id
  where id = p_referred_id and referred_by is null
  returning id into v_linked;

  if v_linked is null then
    return false;
  end if;

  insert into public.coin_ledger(player_id, amount, reason, idempotency_key, metadata)
  values
    (p_referrer_id, v_reward, 'referral_reward', 'referral:' || p_referred_id::text || ':referrer', jsonb_build_object('referred_player_id', p_referred_id)),
    (p_referred_id, v_reward, 'referral_reward', 'referral:' || p_referred_id::text || ':referred', jsonb_build_object('referrer_player_id', p_referrer_id))
  on conflict (idempotency_key) do nothing;

  update public.player_progress
  set aqua_coins = aqua_coins + v_reward, updated_at = now()
  where player_id = p_referrer_id
    and exists (select 1 from public.coin_ledger where idempotency_key = 'referral:' || p_referred_id::text || ':referrer');
  update public.player_progress
  set aqua_coins = aqua_coins + v_reward, updated_at = now()
  where player_id = p_referred_id
    and exists (select 1 from public.coin_ledger where idempotency_key = 'referral:' || p_referred_id::text || ':referred');

  update public.players set referral_rewarded_at = now() where id = p_referred_id;
  return true;
end;
$$;

revoke all on function public.award_aquariva_referral(uuid, uuid) from public, anon, authenticated;
grant execute on function public.award_aquariva_referral(uuid, uuid) to service_role;
