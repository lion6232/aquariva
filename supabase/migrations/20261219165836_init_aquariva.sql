-- AquaRiva initial private game backend.
create table if not exists public.players (
  id uuid primary key default gen_random_uuid(),
  telegram_id bigint not null unique check (telegram_id > 0),
  username text,
  display_name text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create table if not exists public.player_progress (
  player_id uuid primary key references public.players(id) on delete cascade,
  current_level integer not null default 1 check (current_level > 0),
  best_level integer not null default 0 check (best_level >= 0),
  aqua_coins bigint not null default 0 check (aqua_coins >= 0),
  updated_at timestamptz not null default now()
);
create table if not exists public.game_sessions (
  id uuid primary key default gen_random_uuid(),
  player_id uuid not null references public.players(id) on delete cascade,
  level_number integer not null check (level_number > 0),
  board_state jsonb not null,
  move_count integer not null default 0 check (move_count >= 0),
  status text not null default 'active' check (status in ('active', 'completed', 'abandoned')),
  started_at timestamptz not null default now(),
  completed_at timestamptz,
  last_activity_at timestamptz not null default now()
);
create index if not exists game_sessions_player_activity_idx on public.game_sessions (player_id, last_activity_at desc);
create table if not exists public.level_completions (
  player_id uuid not null references public.players(id) on delete cascade,
  level_number integer not null check (level_number > 0),
  moves integer not null check (moves >= 0),
  reward_coins integer not null default 0 check (reward_coins >= 0),
  completed_at timestamptz not null default now(),
  primary key (player_id, level_number)
);
create table if not exists public.coin_ledger (
  id uuid primary key default gen_random_uuid(),
  player_id uuid not null references public.players(id) on delete cascade,
  amount bigint not null check (amount <> 0),
  reason text not null check (length(reason) between 2 and 80),
  idempotency_key text not null unique,
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists coin_ledger_player_created_idx on public.coin_ledger (player_id, created_at desc);
create table if not exists public.anti_cheat_events (
  id uuid primary key default gen_random_uuid(),
  player_id uuid references public.players(id) on delete set null,
  event_type text not null check (length(event_type) between 2 and 80),
  severity smallint not null default 1 check (severity between 1 and 5),
  details jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
alter table public.players enable row level security;
alter table public.player_progress enable row level security;
alter table public.game_sessions enable row level security;
alter table public.level_completions enable row level security;
alter table public.coin_ledger enable row level security;
alter table public.anti_cheat_events enable row level security;
revoke all on table public.players, public.player_progress, public.game_sessions, public.level_completions, public.coin_ledger, public.anti_cheat_events from anon, authenticated;
grant all on table public.players, public.player_progress, public.game_sessions, public.level_completions, public.coin_ledger, public.anti_cheat_events to service_role;
create or replace function public.award_aquariva_level(p_player_id uuid,p_level_number integer,p_moves integer,p_reward integer)
returns boolean language plpgsql security invoker set search_path = public, pg_temp as $$
declare inserted_player_id uuid;
begin
  if p_level_number < 1 or p_moves < 0 or p_reward < 1 or p_reward > 1000 then raise exception 'Invalid level reward parameters'; end if;
  insert into public.level_completions(player_id,level_number,moves,reward_coins)
  values(p_player_id,p_level_number,p_moves,p_reward)
  on conflict(player_id,level_number) do nothing returning player_id into inserted_player_id;
  if inserted_player_id is null then return false; end if;
  update public.player_progress
  set current_level=greatest(current_level,p_level_number+1),best_level=greatest(best_level,p_level_number),aqua_coins=aqua_coins+p_reward,updated_at=now()
  where player_id=p_player_id;
  insert into public.coin_ledger(player_id,amount,reason,idempotency_key,metadata)
  values(p_player_id,p_reward,'level_completion','level:'||p_level_number::text,jsonb_build_object('level',p_level_number,'moves',p_moves));
  return true;
end;
$$;
revoke all on function public.award_aquariva_level(uuid,integer,integer,integer) from public, anon, authenticated;
grant execute on function public.award_aquariva_level(uuid,integer,integer,integer) to service_role;
