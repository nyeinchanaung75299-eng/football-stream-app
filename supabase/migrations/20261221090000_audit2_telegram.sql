-- Audit2 Telegram server-only fixes (T2,T3,T7,T8,T14,T15,T16,T17,T19,
-- T26,T37). Idempotent and additive: safe on production (where the admin
-- bot tables were provisioned live-only) and on a fresh project replay.
-- No secret values are stored in git; scheduler secrets are generated in
-- the database/Vault only when absent, and existing production cron jobs
-- and Vault secrets are never touched.

-- ---------------------------------------------------------------------------
-- T2: admin bot schema that previously existed only on the live project.
-- ---------------------------------------------------------------------------
create table if not exists public.nca_bot_preferences (
  chat_id bigint primary key,
  alert_enabled boolean not null default false,
  monitor_enabled boolean not null default false,
  football_enabled boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create table if not exists public.nca_bot_audit (
  id bigint generated always as identity primary key,
  chat_id bigint not null,
  actor_id bigint,
  action text not null check (char_length(action) between 1 and 64),
  target_id text not null default '' check (char_length(target_id) <= 150),
  created_at timestamptz not null default now()
);
create index if not exists nca_bot_audit_chat_recent_idx
  on public.nca_bot_audit(chat_id, created_at desc);
create table if not exists public.nca_bot_alert_state (
  chat_id bigint not null,
  event_key text not null check (char_length(event_key) between 1 and 240),
  created_at timestamptz not null default now(),
  primary key (chat_id, event_key)
);
create table if not exists public.nca_bot_scheduler (
  id integer primary key check (id = 1),
  secret_sha256 text not null check (secret_sha256 ~ '^[a-f0-9]{64}$')
);
create table if not exists public.nca_bot_match_channels (
  match_id uuid not null references public.matches(id) on delete cascade,
  channel_id uuid not null references public.channels(id) on delete cascade,
  source text not null default 'admin_manual',
  created_at timestamptz not null default now(),
  primary key (match_id, channel_id)
);
-- Delivery-attempt FK to preferences (only addable once preferences exist).
do $fk$
begin
  if to_regclass('public.nca_bot_delivery_attempts') is not null
     and not exists (
       select 1 from pg_constraint
       where conrelid = 'public.nca_bot_delivery_attempts'::regclass
         and conname = 'nca_bot_delivery_attempts_chat_id_fkey'
     ) then
    -- Orphan attempts (chat unsubscribed before the FK existed) would block
    -- the constraint; they are 30-day metadata, safe to drop.
    delete from public.nca_bot_delivery_attempts d
     where not exists (select 1 from public.nca_bot_preferences p
                        where p.chat_id = d.chat_id);
    alter table public.nca_bot_delivery_attempts
      add constraint nca_bot_delivery_attempts_chat_id_fkey
      foreign key (chat_id) references public.nca_bot_preferences(chat_id)
      on delete cascade;
  end if;
end
$fk$;

-- T15: shadow-block list checked before reminder/report writes.
create table if not exists public.nca_bot_blocklist (
  chat_id bigint primary key,
  reason text not null default '' check (char_length(reason) <= 200),
  created_at timestamptz not null default now()
);
-- T7/T8: durable Telegram file_id reuse + per-chat delivery cooldown claim.
create table if not exists public.nca_bot_file_cache (
  kind text not null check (char_length(kind) between 1 and 32),
  sha256 text not null check (sha256 ~ '^[a-f0-9]{64}$'),
  file_id text not null check (char_length(file_id) between 1 and 512),
  updated_at timestamptz not null default now(),
  primary key (kind, sha256)
);
create table if not exists public.nca_bot_delivery_cooldown (
  kind text not null check (char_length(kind) between 1 and 32),
  chat_id bigint not null,
  last_claimed_at timestamptz not null default now(),
  primary key (kind, chat_id)
);
-- T16: named pulse leases (admin pulse overlap guard).
create table if not exists public.nca_bot_leases (
  name text primary key check (char_length(name) between 1 and 64),
  locked_until timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

alter table public.nca_bot_preferences enable row level security;
alter table public.nca_bot_audit enable row level security;
alter table public.nca_bot_alert_state enable row level security;
alter table public.nca_bot_scheduler enable row level security;
alter table public.nca_bot_match_channels enable row level security;
alter table public.nca_bot_blocklist enable row level security;
alter table public.nca_bot_file_cache enable row level security;
alter table public.nca_bot_delivery_cooldown enable row level security;
alter table public.nca_bot_leases enable row level security;
revoke all on public.nca_bot_preferences, public.nca_bot_audit,
  public.nca_bot_alert_state, public.nca_bot_scheduler,
  public.nca_bot_match_channels, public.nca_bot_blocklist,
  public.nca_bot_file_cache, public.nca_bot_delivery_cooldown,
  public.nca_bot_leases from anon, authenticated;
grant select, insert, update, delete on public.nca_bot_preferences,
  public.nca_bot_audit, public.nca_bot_alert_state,
  public.nca_bot_match_channels, public.nca_bot_file_cache,
  public.nca_bot_delivery_cooldown, public.nca_bot_leases to service_role;
grant select on public.nca_bot_scheduler, public.nca_bot_blocklist
  to service_role;
do $seq$
begin
  -- Live audit table may predate this migration with a different sequence.
  if to_regclass('public.nca_bot_audit_id_seq') is not null then
    execute 'grant usage, select on sequence public.nca_bot_audit_id_seq to service_role';
  end if;
end
$seq$;

-- ---------------------------------------------------------------------------
-- T3: dedup lease 2min -> 10min (longer than worst APK/backup handler).
-- ---------------------------------------------------------------------------
alter table public.nca_bot_updates
  alter column locked_until set default now() + interval '10 minutes';
create or replace function public.claim_nca_bot_update(
  p_bot text, p_update_id bigint, p_claim uuid)
returns text language sql security invoker set search_path = public as $$
  with claimed as (
    insert into public.nca_bot_updates(bot,update_id,claim)
    values(p_bot,p_update_id,p_claim)
    on conflict(bot,update_id) do update set claim=excluded.claim,
      locked_until=now()+interval '10 minutes'
      where not nca_bot_updates.completed
        and nca_bot_updates.locked_until < now()
    returning 1
  ) select case when exists(select from claimed) then 'claimed'
      when exists(select from public.nca_bot_updates
                   where bot=p_bot and update_id=p_update_id and completed)
      then 'completed' else 'busy' end;
$$;
revoke all on function public.claim_nca_bot_update(text,bigint,uuid)
  from public, anon, authenticated;
grant execute on function public.claim_nca_bot_update(text,bigint,uuid)
  to service_role;

-- ---------------------------------------------------------------------------
-- T17: blocked chats keep future reminders (marked, not deleted).
-- T37: report_day follows the Myanmar user day, not UTC.
-- ---------------------------------------------------------------------------
alter table public.nca_viewer_reminders
  add column if not exists blocked_at timestamptz;
alter table public.nca_viewer_reports
  alter column report_day
  set default ((now() at time zone 'Asia/Yangon')::date);

-- ---------------------------------------------------------------------------
-- T14/T15: reminder/report RPCs -- exists refreshes due_at, global caps,
-- per-chat+channel report dedup, Yangon report_day.
-- ---------------------------------------------------------------------------
create or replace function public.add_viewer_reminder(
  p_chat_id bigint, p_match_id uuid, p_due_at timestamptz)
returns text language plpgsql security definer set search_path = ''
as $$
begin
  perform pg_advisory_xact_lock(hashtextextended('reminder:' || p_chat_id::text, 0));
  if exists (select 1 from public.nca_bot_blocklist where chat_id = p_chat_id) then
    return 'blocked';
  end if;
  if exists (select 1 from public.nca_viewer_reminders
             where chat_id = p_chat_id and match_id = p_match_id
               and delivered_at is null) then
    -- Kickoff may have moved since the reminder was set (T14).
    update public.nca_viewer_reminders
       set due_at = p_due_at, retry_after = null, blocked_at = null
     where chat_id = p_chat_id and match_id = p_match_id
       and delivered_at is null;
    return 'exists';
  end if;
  if (select count(*) from public.nca_viewer_reminders
      where chat_id = p_chat_id and delivered_at is null) >= 50 then
    return 'cap';
  end if;
  if (select count(*) from public.nca_viewer_reminders
      where delivered_at is null) >= 20000 then
    return 'global_cap';
  end if;
  insert into public.nca_viewer_reminders(chat_id, match_id, due_at)
  values (p_chat_id, p_match_id, p_due_at)
  on conflict (chat_id, match_id) do update
    set due_at = excluded.due_at, delivered_at = null,
        retry_after = null, blocked_at = null;
  return 'ok';
end $$;
revoke all on function public.add_viewer_reminder(bigint, uuid, timestamptz)
  from public, anon, authenticated;
grant execute on function public.add_viewer_reminder(bigint, uuid, timestamptz)
  to service_role;

create or replace function public.add_viewer_report(
  p_chat_id bigint, p_channel_id uuid, p_line_id uuid)
returns text language plpgsql security definer set search_path = ''
as $$
declare
  inserted_id bigint;
  today date := (now() at time zone 'Asia/Yangon')::date;
begin
  perform pg_advisory_xact_lock(hashtextextended('report:' || p_chat_id::text, 0));
  if exists (select 1 from public.nca_bot_blocklist where chat_id = p_chat_id) then
    return 'blocked';
  end if;
  -- One report per chat+channel per Myanmar day, across lines (T15).
  if exists (select 1 from public.nca_viewer_reports
             where chat_id = p_chat_id and channel_id = p_channel_id
               and report_day = today) then
    return 'duplicate';
  end if;
  if (select count(*) from public.nca_viewer_reports
      where chat_id = p_chat_id
        and created_at >= now() - interval '1 hour') >= 10 then
    return 'cap';
  end if;
  if (select count(*) from public.nca_viewer_reports
      where created_at >= now() - interval '1 hour') >= 1000 then
    return 'global_cap';
  end if;
  insert into public.nca_viewer_reports(chat_id, channel_id, line_id, report_day)
  values (p_chat_id, p_channel_id, p_line_id, today)
  on conflict (chat_id, line_id, report_day) do nothing
  returning id into inserted_id;
  return case when inserted_id is null then 'duplicate' else 'ok' end;
end $$;
revoke all on function public.add_viewer_report(bigint, uuid, uuid)
  from public, anon, authenticated;
grant execute on function public.add_viewer_report(bigint, uuid, uuid)
  to service_role;

-- ---------------------------------------------------------------------------
-- T7/T8: atomic delivery cooldown claim (true = caller may deliver).
-- ---------------------------------------------------------------------------
create or replace function public.claim_bot_delivery(
  p_kind text, p_chat_id bigint, p_cooldown_seconds integer)
returns boolean language plpgsql security definer set search_path = ''
as $$
declare claimed boolean;
begin
  insert into public.nca_bot_delivery_cooldown(kind, chat_id, last_claimed_at)
  values (p_kind, p_chat_id, now())
  on conflict (kind, chat_id) do update
    set last_claimed_at = now()
    where public.nca_bot_delivery_cooldown.last_claimed_at
          < now() - make_interval(secs => greatest(p_cooldown_seconds, 0))
  returning true into claimed;
  return coalesce(claimed, false);
end $$;
revoke all on function public.claim_bot_delivery(text, bigint, integer)
  from public, anon, authenticated;
grant execute on function public.claim_bot_delivery(text, bigint, integer)
  to service_role;

-- ---------------------------------------------------------------------------
-- T16: atomic named lease (true = acquired until now()+p_seconds).
-- ---------------------------------------------------------------------------
create or replace function public.acquire_bot_lease(
  p_name text, p_seconds integer)
returns boolean language plpgsql security definer set search_path = ''
as $$
declare acquired boolean;
begin
  insert into public.nca_bot_leases(name, locked_until, updated_at)
  values (p_name, now() + make_interval(secs => greatest(p_seconds, 1)), now())
  on conflict (name) do update
    set locked_until = now() + make_interval(secs => greatest(p_seconds, 1)),
        updated_at = now()
    where public.nca_bot_leases.locked_until < now()
  returning true into acquired;
  return coalesce(acquired, false);
end $$;
revoke all on function public.acquire_bot_lease(text, integer)
  from public, anon, authenticated;
grant execute on function public.acquire_bot_lease(text, integer)
  to service_role;

-- ---------------------------------------------------------------------------
-- T19: atomic admin mutations with audit in the same transaction.
-- ---------------------------------------------------------------------------
create or replace function public.set_bot_prefs(
  p_chat_id bigint, p_actor_id bigint, p_action text,
  p_alert boolean, p_monitor boolean, p_football boolean)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare result jsonb;
begin
  insert into public.nca_bot_preferences(
    chat_id, alert_enabled, monitor_enabled, football_enabled, updated_at)
  values (p_chat_id, coalesce(p_alert, false), coalesce(p_monitor, false),
          coalesce(p_football, false), now())
  on conflict (chat_id) do update set
    alert_enabled = coalesce(p_alert, public.nca_bot_preferences.alert_enabled),
    monitor_enabled = coalesce(p_monitor, public.nca_bot_preferences.monitor_enabled),
    football_enabled = coalesce(p_football, public.nca_bot_preferences.football_enabled),
    updated_at = now()
  returning jsonb_build_object(
    'chat_id', chat_id, 'alert_enabled', alert_enabled,
    'monitor_enabled', monitor_enabled,
    'football_enabled', football_enabled) into result;
  insert into public.nca_bot_audit(chat_id, actor_id, action, target_id)
  values (p_chat_id, p_actor_id, left(coalesce(p_action, 'prefs'), 64), '');
  return result;
end $$;
revoke all on function public.set_bot_prefs(bigint,bigint,text,boolean,boolean,boolean)
  from public, anon, authenticated;
grant execute on function public.set_bot_prefs(bigint,bigint,text,boolean,boolean,boolean)
  to service_role;

create or replace function public.toggle_channel_bot(
  p_chat_id bigint, p_actor_id bigint, p_channel_id uuid,
  p_expected boolean, p_new boolean)
returns text language plpgsql security definer set search_path = ''
as $$
declare changed integer;
begin
  update public.channels
     set is_active = p_new, updated_at = now()
   where id = p_channel_id and is_active = p_expected;
  get diagnostics changed = row_count;
  if changed = 0 then
    return case when exists (select 1 from public.channels
                              where id = p_channel_id)
                then 'already' else 'not_found' end;
  end if;
  insert into public.nca_bot_audit(chat_id, actor_id, action, target_id)
  values (p_chat_id, p_actor_id,
          case when p_new then 'channel_enable' else 'channel_disable' end,
          p_channel_id::text);
  return 'ok';
end $$;
revoke all on function public.toggle_channel_bot(bigint,bigint,uuid,boolean,boolean)
  from public, anon, authenticated;
grant execute on function public.toggle_channel_bot(bigint,bigint,uuid,boolean,boolean)
  to service_role;

create or replace function public.map_match_channel_bot(
  p_chat_id bigint, p_actor_id bigint, p_match_id uuid,
  p_channel_id uuid, p_add boolean)
returns text language plpgsql security definer set search_path = ''
as $$
begin
  if p_add then
    insert into public.nca_bot_match_channels(match_id, channel_id, source)
    values (p_match_id, p_channel_id, 'admin_manual')
    on conflict (match_id, channel_id) do nothing;
  else
    delete from public.nca_bot_match_channels
     where match_id = p_match_id and channel_id = p_channel_id;
  end if;
  insert into public.nca_bot_audit(chat_id, actor_id, action, target_id)
  values (p_chat_id, p_actor_id,
          case when p_add then 'mapmatch' else 'unmapmatch' end,
          p_match_id::text || ':' || p_channel_id::text);
  return 'ok';
end $$;
revoke all on function public.map_match_channel_bot(bigint,bigint,uuid,uuid,boolean)
  from public, anon, authenticated;
grant execute on function public.map_match_channel_bot(bigint,bigint,uuid,uuid,boolean)
  to service_role;

-- ---------------------------------------------------------------------------
-- T2 (fresh deploy) + T15/T26 retention. Production-safe: the admin pulse
-- secret/cron are created only when the scheduler row is absent; an
-- existing live setup (unknown Vault secret name) is left untouched.
-- ---------------------------------------------------------------------------
do $setup$
declare pulse_key text;
begin
  if to_regprocedure('cron.schedule(text,text,text)') is null then
    raise notice 'pg_cron not present; Telegram schedules unchanged here';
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
  $job$);
  if not exists (select 1 from public.nca_bot_scheduler where id = 1)
     and to_regprocedure('vault.create_secret(text,text,text,uuid)') is not null
     and to_regclass('nca_private.backend_config') is not null then
    pulse_key := replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '');
    perform vault.create_secret(pulse_key, 'nca_private_admin_pulse',
      'Private admin bot scheduler');
    insert into public.nca_bot_scheduler values
      (1, encode(sha256(convert_to(pulse_key, 'UTF8')), 'hex'));
    perform cron.schedule('nca-private-admin-pulse', '*/2 * * * *', $job$
      select nca_private.post_edge_function(
        'telegram-admin',
        jsonb_build_object('Content-Type','application/json','x-nca-pulse-key',
          (select decrypted_secret from vault.decrypted_secrets
            where name = 'nca_private_admin_pulse' limit 1)),
        '{}'::jsonb, 50000);
    $job$);
  end if;
end
$setup$;

notify pgrst, 'reload schema';
