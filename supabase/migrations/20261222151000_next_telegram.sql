-- Next-audit Telegram fixes (T-1/T-14/T-25/T-29, T2-3/T2-5/T2-7/T2-9/
-- T2-27/T2-29/T-34). Idempotent and additive; no secret values in git.
-- Apply BEFORE deploying the bot functions; code tolerates absence.

-- T2-9: digest deliveries must satisfy the kind check.
do $kind$
begin
  if to_regclass('public.nca_bot_delivery_attempts') is not null then
    alter table public.nca_bot_delivery_attempts
      drop constraint if exists nca_bot_delivery_attempts_kind_check;
    alter table public.nca_bot_delivery_attempts
      add constraint nca_bot_delivery_attempts_kind_check
      check (kind in ('health','readiness','football','digest'));
  end if;
end $kind$;

-- T-4: stable probe-transition identity across partial-429 retries.
alter table public.channel_lines
  add column if not exists telegram_probe_streak_started_at timestamptz;

-- T-34: score pair for correction detection.
alter table public.nca_bot_score_state
  add column if not exists home_score integer,
  add column if not exists away_score integer;

-- T2-29: scheduler secret rotation overlap (prev hash + expiry).
alter table public.nca_bot_scheduler
  add column if not exists prev_secret_sha256 text
    check (prev_secret_sha256 is null or prev_secret_sha256 ~ '^[a-f0-9]{64}$'),
  add column if not exists prev_expires_at timestamptz;
alter table public.nca_viewer_scheduler
  add column if not exists prev_secret_sha256 text
    check (prev_secret_sha256 is null or prev_secret_sha256 ~ '^[a-f0-9]{64}$'),
  add column if not exists prev_expires_at timestamptz;

-- T2-7: NFC-normalize stored favorite keys (legacy mark-stripped keys
-- are still matched in code; users need not re-add).
update public.nca_viewer_favorites
   set team_key = normalize(team_key, NFC)
 where team_key <> normalize(team_key, NFC);

-- T-14: atomic favorite add (cap 10, language refresh, blocklist).
create or replace function public.add_viewer_favorite(
  p_chat_id bigint, p_team_key text, p_team_name text,
  p_language_code text, p_legacy_key text default null)
returns text language plpgsql security definer set search_path = ''
as $$
begin
  perform pg_advisory_xact_lock(hashtextextended('fav:' || p_chat_id::text, 0));
  if exists (select 1 from public.nca_bot_blocklist where chat_id = p_chat_id) then
    return 'blocked';
  end if;
  if exists (select 1 from public.nca_viewer_favorites
             where chat_id = p_chat_id
               and team_key in (p_team_key, coalesce(p_legacy_key, p_team_key))) then
    update public.nca_viewer_favorites
       set language_code = case when p_language_code = 'my' then 'my' else 'en' end
     where chat_id = p_chat_id
       and team_key in (p_team_key, coalesce(p_legacy_key, p_team_key));
    return 'exists';
  end if;
  if (select count(*) from public.nca_viewer_favorites
      where chat_id = p_chat_id) >= 10 then
    return 'cap';
  end if;
  insert into public.nca_viewer_favorites(chat_id, team_key, team_name, language_code)
  values (p_chat_id, p_team_key, p_team_name,
          case when p_language_code = 'my' then 'my' else 'en' end)
  on conflict (chat_id, team_key) do nothing;
  return 'ok';
end $$;
revoke all on function public.add_viewer_favorite(bigint,text,text,text,text)
  from public, anon, authenticated;
grant execute on function public.add_viewer_favorite(bigint,text,text,text,text)
  to service_role;

-- T-1: favorite reminder queue with blocklist + per-chat/global caps.
create or replace function public.queue_favorite_reminders(p_rows jsonb)
returns integer language plpgsql security definer set search_path = ''
as $$
declare
  row jsonb;
  queued integer := 0;
  inserted integer;
begin
  if jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) > 1000 then
    return 0;
  end if;
  for row in select * from jsonb_array_elements(p_rows) loop
    if exists (select 1 from public.nca_bot_blocklist
               where chat_id = (row->>'chat_id')::bigint) then
      continue;
    end if;
    if (select count(*) from public.nca_viewer_reminders
        where delivered_at is null) >= 20000 then
      exit;
    end if;
    if (select count(*) from public.nca_viewer_reminders
        where chat_id = (row->>'chat_id')::bigint
          and delivered_at is null) >= 50
       and not exists (select 1 from public.nca_viewer_reminders
                       where chat_id = (row->>'chat_id')::bigint
                         and match_id = (row->>'match_id')::uuid) then
      continue;
    end if;
    insert into public.nca_viewer_reminders(chat_id, match_id, due_at, language_code)
    values ((row->>'chat_id')::bigint, (row->>'match_id')::uuid,
            (row->>'due_at')::timestamptz,
            case when row->>'language_code' = 'en' then 'en' else 'my' end)
    on conflict (chat_id, match_id) do nothing;
    get diagnostics inserted = row_count;
    queued := queued + inserted;
  end loop;
  return queued;
end $$;
revoke all on function public.queue_favorite_reminders(jsonb)
  from public, anon, authenticated;
grant execute on function public.queue_favorite_reminders(jsonb) to service_role;

-- T2-5: cross-isolate delivery single-flight lease.
create table if not exists public.nca_bot_delivery_leases (
  kind text primary key check (char_length(kind) between 1 and 32),
  claim uuid not null,
  locked_until timestamptz not null default now()
);
alter table public.nca_bot_delivery_leases enable row level security;
revoke all on public.nca_bot_delivery_leases from anon, authenticated;
grant select, insert, update, delete on public.nca_bot_delivery_leases
  to service_role;
create or replace function public.claim_bot_delivery_lease(
  p_kind text, p_claim uuid, p_seconds integer)
returns boolean language plpgsql security definer set search_path = ''
as $$
declare claimed boolean;
begin
  insert into public.nca_bot_delivery_leases(kind, claim, locked_until)
  values (p_kind, p_claim, now() + make_interval(secs => greatest(p_seconds, 1)))
  on conflict (kind) do update
    set claim = excluded.claim, locked_until = excluded.locked_until
    where public.nca_bot_delivery_leases.locked_until < now()
  returning true into claimed;
  return coalesce(claimed, false);
end $$;
create or replace function public.release_bot_delivery_lease(
  p_kind text, p_claim uuid)
returns boolean language plpgsql security definer set search_path = ''
as $$
declare released boolean;
begin
  delete from public.nca_bot_delivery_leases
   where kind = p_kind and claim = p_claim
  returning true into released;
  return coalesce(released, false);
end $$;
revoke all on function public.claim_bot_delivery_lease(text,uuid,integer),
  public.release_bot_delivery_lease(text,uuid) from public, anon, authenticated;
grant execute on function public.claim_bot_delivery_lease(text,uuid,integer),
  public.release_bot_delivery_lease(text,uuid) to service_role;

-- T-36: pulse lease release.
create or replace function public.release_bot_lease(p_name text)
returns boolean language plpgsql security definer set search_path = ''
as $$
declare released boolean;
begin
  update public.nca_bot_leases set locked_until = now(), updated_at = now()
   where name = p_name
  returning true into released;
  return coalesce(released, false);
end $$;
revoke all on function public.release_bot_lease(text)
  from public, anon, authenticated;
grant execute on function public.release_bot_lease(text) to service_role;

-- T2-3: newest my_chat_member update wins.
create table if not exists public.nca_bot_chat_member_state (
  bot text not null check (bot in ('viewer','admin')),
  chat_id bigint not null,
  last_update_id bigint not null,
  updated_at timestamptz not null default now(),
  primary key (bot, chat_id)
);
alter table public.nca_bot_chat_member_state enable row level security;
revoke all on public.nca_bot_chat_member_state from anon, authenticated;
grant select, insert, update, delete on public.nca_bot_chat_member_state
  to service_role;
create or replace function public.claim_chat_member_update(
  p_bot text, p_chat_id bigint, p_update_id bigint)
returns boolean language plpgsql security definer set search_path = ''
as $$
declare claimed boolean;
begin
  insert into public.nca_bot_chat_member_state(bot, chat_id, last_update_id)
  values (p_bot, p_chat_id, p_update_id)
  on conflict (bot, chat_id) do update
    set last_update_id = excluded.last_update_id, updated_at = now()
    where public.nca_bot_chat_member_state.last_update_id < excluded.last_update_id
  returning true into claimed;
  return coalesce(claimed, false);
end $$;
revoke all on function public.claim_chat_member_update(text,bigint,bigint)
  from public, anon, authenticated;
grant execute on function public.claim_chat_member_update(text,bigint,bigint)
  to service_role;

-- T-29: durable menu-cleanup flag.
create table if not exists public.nca_bot_menu_cleanup (
  chat_id bigint primary key,
  cleaned_at timestamptz not null default now()
);
alter table public.nca_bot_menu_cleanup enable row level security;
revoke all on public.nca_bot_menu_cleanup from anon, authenticated;
grant select, insert, update, delete on public.nca_bot_menu_cleanup
  to service_role;

-- T2-27: drop plaintext search-token rows (10-minute TTL anyway).
delete from public.nca_bot_search_tokens
 where query !~ '^[A-Za-z0-9_-]+$';

-- T-25: retention for new tables. Favorites/digest subs are opt-in and
-- retained until /forgetme, /unsubscribe or block (documented policy);
-- score-state and stale mappings are cleaned here.
do $setup$
begin
  if to_regprocedure('cron.schedule(text,text,text)') is null then
    raise notice 'pg_cron not present; Telegram retention unchanged here';
    return;
  end if;
  perform cron.schedule('nca-telegram-retention', '23 3 * * *', $job$
    delete from public.nca_bot_updates where created_at < now() - interval '48 hours';
    delete from public.nca_bot_alert_state where created_at < now() - interval '30 days';
    delete from public.nca_bot_audit where created_at < now() - interval '90 days';
    delete from public.nca_bot_delivery_attempts where created_at < now() - interval '30 days';
    delete from public.nca_bot_delivery_cooldown where last_claimed_at < now() - interval '7 days';
    delete from public.nca_viewer_reminders where due_at < now() - interval '7 days';
    delete from public.nca_viewer_reports where created_at < now() - interval '30 days';
    delete from public.nca_bot_search_tokens where expires_at < now();
    delete from public.nca_bot_pending_actions where expires_at < now();
    delete from public.nca_bot_leases where locked_until < now() - interval '7 days';
    delete from public.nca_bot_file_cache where updated_at < now() - interval '90 days';
    delete from public.nca_bot_blocklist where created_at < now() - interval '365 days';
    delete from public.nca_bot_score_state where updated_at < now() - interval '3 days';
    delete from public.nca_bot_delivery_leases where locked_until < now() - interval '1 day';
    delete from public.nca_bot_chat_member_state where updated_at < now() - interval '365 days';
    delete from public.nca_bot_match_channels mc
     using public.matches m
     where m.id = mc.match_id and m.is_finished
       and m.kickoff_at < now() - interval '7 days';
    delete from public.nca_bot_preferences p
     where p.updated_at < now() - interval '365 days'
       and not p.alert_enabled and not p.monitor_enabled
       and not p.football_enabled;
  $job$);
end
$setup$;

notify pgrst, 'reload schema';
