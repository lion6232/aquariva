create table public.daily_reward_claims (
  id uuid primary key default gen_random_uuid(),
  player_id uuid not null references public.players(id) on delete cascade,
  reward_date date not null,
  amount integer not null check (amount > 0 and amount <= 100000),
  created_at timestamptz not null default now(),
  constraint daily_reward_claims_player_date_key unique (player_id, reward_date)
);

create index daily_reward_claims_reward_date_idx
  on public.daily_reward_claims (reward_date desc);

alter table public.daily_reward_claims enable row level security;
revoke all on table public.daily_reward_claims from public, anon, authenticated;
grant all on table public.daily_reward_claims to service_role;

create or replace function public.claim_aquariva_daily_reward(
  p_player_id uuid,
  p_reward integer default 25
)
returns table (
  awarded boolean,
  reward integer,
  reward_date date,
  aqua_coins bigint
)
language plpgsql
set search_path = ''
as $$
declare
  v_today date := (now() at time zone 'UTC')::date;
  v_inserted_id uuid;
  v_balance bigint;
begin
  if p_player_id is null or p_reward is null or p_reward < 1 or p_reward > 100000 then
    raise exception 'Invalid daily reward parameters';
  end if;

  select pp.aqua_coins
    into v_balance
    from public.player_progress pp
    where pp.player_id = p_player_id
    for update;

  if not found then
    raise exception 'Player progress not found';
  end if;

  insert into public.daily_reward_claims (player_id, reward_date, amount)
    values (p_player_id, v_today, p_reward)
    on conflict (player_id, reward_date) do nothing
    returning id into v_inserted_id;

  if v_inserted_id is not null then
    update public.player_progress
      set aqua_coins = aqua_coins + p_reward,
          updated_at = now()
      where player_id = p_player_id
      returning aqua_coins into v_balance;

    insert into public.coin_ledger (player_id, amount, reason, idempotency_key, metadata)
      values (
        p_player_id,
        p_reward,
        'daily_reward',
        'daily:' || to_char(v_today, 'YYYY-MM-DD'),
        jsonb_build_object('reward_date', v_today, 'reward', p_reward)
      )
      on conflict (player_id, idempotency_key) do nothing;

    return query select true, p_reward, v_today, v_balance;
  else
    return query select false, 0, v_today, v_balance;
  end if;
end;
$$;

revoke all on function public.claim_aquariva_daily_reward(uuid, integer) from public, anon, authenticated;
grant execute on function public.claim_aquariva_daily_reward(uuid, integer) to service_role;
