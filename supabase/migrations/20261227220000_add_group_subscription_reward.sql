create table if not exists public.group_subscription_claims (
  player_id uuid primary key references public.players(id) on delete cascade,
  amount integer not null default 50 check (amount = 50),
  created_at timestamptz not null default now()
);

alter table public.group_subscription_claims enable row level security;
revoke all on table public.group_subscription_claims from anon, authenticated;
grant all on table public.group_subscription_claims to service_role;

create or replace function public.claim_aquariva_group_subscription(p_player_id uuid)
returns jsonb
language plpgsql
security invoker
set search_path = public, pg_temp
as $$
declare
  inserted_player_id uuid;
  reward_amount integer := 50;
begin
  perform 1 from public.player_progress where player_id = p_player_id for update;
  if not found then raise exception 'Player progress not found'; end if;

  insert into public.group_subscription_claims(player_id, amount)
  values (p_player_id, reward_amount)
  on conflict (player_id) do nothing
  returning player_id into inserted_player_id;

  if inserted_player_id is null then
    return jsonb_build_object('awarded', false, 'reward', 0);
  end if;

  update public.player_progress
  set aqua_coins = aqua_coins + reward_amount, updated_at = now()
  where player_id = p_player_id;

  insert into public.coin_ledger(player_id, amount, reason, idempotency_key, metadata)
  values (
    p_player_id,
    reward_amount,
    'group_subscription_reward',
    'group_subscription:' || p_player_id::text,
    jsonb_build_object('group', '@AquaRiva_game')
  );

  return jsonb_build_object('awarded', true, 'reward', reward_amount);
end;
$$;

revoke all on function public.claim_aquariva_group_subscription(uuid) from public, anon, authenticated;
grant execute on function public.claim_aquariva_group_subscription(uuid) to service_role;
