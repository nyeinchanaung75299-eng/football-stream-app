-- Improvements Telegram batch (NEW-T4/T5, B3 #29, F8 #98).
-- Idempotent and additive. No secret values in git. Apply before
-- deploying the bot functions; the code also tolerates these objects
-- being absent (pre-migration) by falling back / no-op.

-- NEW-T5: remember each reminder chat's language so the pulse
-- message/button are localized (legacy rows default to Myanmar).
alter table public.nca_viewer_reminders
  add column if not exists language_code text
  check (language_code in ('my', 'en'));

-- B3 #29: opt-in favorite-team alerts (max 10 per chat, enforced in
-- the bot; team_key is the normalized matching key).
create table if not exists public.nca_viewer_favorites (
  chat_id bigint not null,
  team_key text not null check (char_length(team_key) between 2 and 60),
  team_name text not null check (char_length(team_name) between 1 and 60),
  language_code text not null default 'my'
    check (language_code in ('my', 'en')),
  created_at timestamptz not null default now(),
  primary key (chat_id, team_key)
);
create index if not exists nca_viewer_favorites_team_idx
  on public.nca_viewer_favorites(team_key);

-- NEW-T4: durable goal-score debounce across isolates/cold starts.
-- Rows are pruned by the admin pulse after 3 days.
create table if not exists public.nca_bot_score_state (
  match_id uuid primary key references public.matches(id) on delete cascade,
  total_goals integer not null default 0 check (total_goals >= 0),
  updated_at timestamptz not null default now()
);
create index if not exists nca_bot_score_state_updated_idx
  on public.nca_bot_score_state(updated_at);

-- F8 #98: opt-in admin daily digest subscriptions (08:00 MMT).
create table if not exists public.nca_bot_digest_subs (
  chat_id bigint primary key,
  created_at timestamptz not null default now()
);

alter table public.nca_viewer_favorites enable row level security;
alter table public.nca_bot_score_state enable row level security;
alter table public.nca_bot_digest_subs enable row level security;
revoke all on public.nca_viewer_favorites, public.nca_bot_score_state,
  public.nca_bot_digest_subs from anon, authenticated;
grant select, insert, update, delete on public.nca_viewer_favorites,
  public.nca_bot_score_state, public.nca_bot_digest_subs to service_role;

notify pgrst, 'reload schema';
