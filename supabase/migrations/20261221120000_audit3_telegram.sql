-- Audit3 Telegram fixes (T3-3, T3-11, T3-12, T3-40, T3-41).
-- Idempotent and additive. No secret values in git.

-- T3-3: release a delivery cooldown claim when delivery did not happen
-- (failure/busy), so the user is not locked out by a transient error.
create or replace function public.release_bot_delivery(
  p_kind text, p_chat_id bigint)
returns boolean language plpgsql security definer set search_path = ''
as $$
declare released boolean;
begin
  delete from public.nca_bot_delivery_cooldown
   where kind = p_kind and chat_id = p_chat_id
  returning true into released;
  return coalesce(released, false);
end $$;
revoke all on function public.release_bot_delivery(text, bigint)
  from public, anon, authenticated;
grant execute on function public.release_bot_delivery(text, bigint)
  to service_role;

-- T3-11: DB-backed admin search tokens (cross-isolate, Myanmar queries).
create table if not exists public.nca_bot_search_tokens (
  token text primary key check (char_length(token) between 8 and 64),
  query text not null check (char_length(query) between 1 and 128),
  expires_at timestamptz not null,
  created_at timestamptz not null default now()
);
-- T3-12: one-time pending map/unmap confirmations (server nonce).
create table if not exists public.nca_bot_pending_actions (
  nonce text primary key check (char_length(nonce) between 8 and 64),
  chat_id bigint not null,
  action text not null check (action in ('map', 'unmap')),
  match_id uuid not null,
  channel_id uuid not null,
  expires_at timestamptz not null,
  created_at timestamptz not null default now()
);
alter table public.nca_bot_search_tokens enable row level security;
alter table public.nca_bot_pending_actions enable row level security;
revoke all on public.nca_bot_search_tokens,
  public.nca_bot_pending_actions from anon, authenticated;
grant select, insert, update, delete on public.nca_bot_search_tokens,
  public.nca_bot_pending_actions to service_role;

-- T3-12: map RPC reports no-op outcomes and does not audit them.
create or replace function public.map_match_channel_bot(
  p_chat_id bigint, p_actor_id bigint, p_match_id uuid,
  p_channel_id uuid, p_add boolean)
returns text language plpgsql security definer set search_path = ''
as $$
declare changed integer;
begin
  if p_add then
    insert into public.nca_bot_match_channels(match_id, channel_id, source)
    values (p_match_id, p_channel_id, 'admin_manual')
    on conflict (match_id, channel_id) do nothing;
  else
    delete from public.nca_bot_match_channels
     where match_id = p_match_id and channel_id = p_channel_id;
  end if;
  get diagnostics changed = row_count;
  if changed = 0 then
    return case when p_add then 'already' else 'not_mapped' end;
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

-- T3-40: indexes for reminder/report global-cap counts and pulse scans.
create index if not exists nca_viewer_reminders_due_idx
  on public.nca_viewer_reminders(due_at) where delivered_at is null;
create index if not exists nca_viewer_reminders_created_idx
  on public.nca_viewer_reminders(created_at);
create index if not exists nca_viewer_reports_created_idx
  on public.nca_viewer_reports(created_at);
create index if not exists nca_bot_delivery_attempts_created_idx
  on public.nca_bot_delivery_attempts(created_at);

-- T3-40/T3-41: complete retention, drop superseded retention crons,
-- and (re)create the admin pulse cron idempotently: scheduler row and
-- cron job are checked separately, Vault name collisions are handled.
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
    delete from public.nca_bot_search_tokens where expires_at < now();
    delete from public.nca_bot_pending_actions where expires_at < now();
    delete from public.nca_bot_leases where locked_until < now() - interval '7 days';
    delete from public.nca_bot_file_cache where updated_at < now() - interval '90 days';
    delete from public.nca_bot_blocklist where created_at < now() - interval '365 days';
    delete from public.nca_bot_preferences p
     where p.updated_at < now() - interval '365 days'
       and not p.alert_enabled and not p.monitor_enabled
       and not p.football_enabled;
  $job$);
  -- Superseded by nca-telegram-retention above (T3-40).
  if exists (select 1 from cron.job where jobname = 'nca-viewer-tools-retention') then
    perform cron.unschedule('nca-viewer-tools-retention');
  end if;
  -- Admin pulse: create scheduler secret only when absent; (re)create
  -- the cron job whenever it is missing, even if the row exists.
  if not exists (select 1 from public.nca_bot_scheduler where id = 1)
     and to_regprocedure('vault.create_secret(text,text,text,uuid)') is not null
     and to_regclass('nca_private.backend_config') is not null
     and not exists (select 1 from vault.secrets
                      where name = 'nca_private_admin_pulse') then
    pulse_key := replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '');
    perform vault.create_secret(pulse_key, 'nca_private_admin_pulse',
      'Private admin bot scheduler');
    insert into public.nca_bot_scheduler values
      (1, encode(sha256(convert_to(pulse_key, 'UTF8')), 'hex'))
    on conflict (id) do nothing;
  end if;
  if exists (select 1 from public.nca_bot_scheduler where id = 1)
     and to_regclass('nca_private.backend_config') is not null
     and not exists (select 1 from cron.job
                      where jobname = 'nca-private-admin-pulse') then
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
