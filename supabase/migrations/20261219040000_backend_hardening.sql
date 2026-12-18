-- Backend hardening: Backend-2/14/16/20/21/22/32.
-- Append-only migration; old APKs keep working (new RPC parameters all
-- have defaults, legacy gateway secret remains accepted during rotation).

-- ---------------------------------------------------------------------------
-- Backend-20/21: push campaign idempotency + bulk monotonic delivery counts
-- ---------------------------------------------------------------------------
alter table public.viewer_notification_campaigns
  add column if not exists payload_hash text,
  add column if not exists lease_expires_at timestamptz;
alter table public.viewer_notification_campaigns
  drop constraint if exists viewer_notification_campaigns_state_check;
alter table public.viewer_notification_campaigns
  add constraint viewer_notification_campaigns_state_check
  check (state in ('sending','accepted','failed','unknown'));

create or replace function public.apply_viewer_delivery_counts(p_counts jsonb)
returns integer language plpgsql security definer set search_path = ''
as $$
declare updated_count integer;
begin
  if p_counts is null or jsonb_typeof(p_counts) <> 'array'
     or jsonb_array_length(p_counts) > 500 then
    raise exception 'Invalid delivery counts';
  end if;
  with incoming as (
    select (item->>'id')::uuid as id, (item->>'delivered')::integer as delivered
    from jsonb_array_elements(p_counts) item
    where item->>'id' ~ '^[0-9a-fA-F-]{36}$'
      and (item->>'delivered') ~ '^[0-9]{1,9}$'
  ), applied as (
    update public.viewer_notification_campaigns c
    set delivered = greatest(coalesce(c.delivered, 0), i.delivered)
    from incoming i
    where c.id = i.id and c.state = 'accepted' and i.delivered >= 1
    returning c.id
  )
  select count(*) into updated_count from applied;
  return updated_count;
end $$;
revoke all on function public.apply_viewer_delivery_counts(jsonb)
  from public, anon, authenticated;
grant execute on function public.apply_viewer_delivery_counts(jsonb)
  to service_role;

-- ---------------------------------------------------------------------------
-- Backend-2: anonymous installation RPCs — creation cap, token-replace
-- guard, optional server-issued installation secret for new APKs.
-- Legacy rows (secret_hash null) keep the old UUID-only behaviour so old
-- APKs do not break; once a secret is registered it is required for
-- token changes.
-- ---------------------------------------------------------------------------
alter table nca_private.viewer_installations
  add column if not exists created_at timestamptz,
  add column if not exists token_updated_at timestamptz,
  add column if not exists secret_hash text;
update nca_private.viewer_installations
  set created_at = coalesce(created_at, last_seen),
      token_updated_at = coalesce(token_updated_at, last_seen)
  where created_at is null or token_updated_at is null;
alter table nca_private.viewer_installations
  alter column created_at set default now();
create index if not exists viewer_installations_created_at_idx
  on nca_private.viewer_installations (created_at desc);

drop function if exists public.note_viewer_installation(uuid, text, boolean);
create function public.note_viewer_installation(
  p_installation_id uuid,
  p_token text default null,
  p_update_token boolean default false,
  p_installation_secret text default null
) returns void language plpgsql security definer set search_path = ''
as $$
declare
  new_token text;
  existing nca_private.viewer_installations;
  secret_ok boolean;
begin
  if p_installation_id is null then raise exception 'Installation required'; end if;
  perform pg_advisory_xact_lock(hashtextextended(p_installation_id::text, 7));
  select * into existing from nca_private.viewer_installations
    where id = p_installation_id for update;

  if not found then
    -- Bound unbounded row creation from random UUIDs. The cap is far
    -- above legitimate install rates; it only bites during abuse.
    if (select count(*) from nca_private.viewer_installations
        where created_at > now() - interval '1 hour') >= 10000 then
      raise exception 'Installation rate limit' using errcode = '54000';
    end if;
  end if;

  secret_ok := existing.secret_hash is null
    or (p_installation_secret is not null
        and existing.secret_hash = encode(
          extensions.digest(p_installation_secret, 'sha256'), 'hex'));

  if p_update_token and p_token is not null then
    new_token := btrim(p_token);
    if char_length(new_token) not between 32 and 4096
       or new_token !~ '^[A-Za-z0-9_:.\-]+$' then
      raise exception 'Invalid messaging token';
    end if;
    if not secret_ok then
      raise exception 'Installation secret required' using errcode = '42501';
    end if;
    -- Token replacement guard: a leaked/guessed UUID cannot silently
    -- hijack push delivery right after the real device registered.
    -- Clearing (opt-out) stays allowed; replacement is allowed when no
    -- token is set, the token is unchanged, it is >24h old, or the
    -- installation has been unseen for >7 days.
    if existing.id is not null and existing.token is not null
       and existing.token <> new_token
       and existing.token_updated_at > now() - interval '24 hours'
       and existing.last_seen > now() - interval '7 days' then
      new_token := existing.token;
    end if;
    perform pg_advisory_xact_lock(hashtextextended(new_token, 0));
    update nca_private.viewer_installations
      set token = null where token = new_token and id <> p_installation_id;
  end if;

  insert into nca_private.viewer_installations as v(id, token, token_updated_at)
  values (p_installation_id, new_token,
          case when new_token is not null then now() end)
  on conflict (id) do update set
    token = case when p_update_token then new_token else v.token end,
    token_updated_at = case
      when p_update_token and new_token is distinct from v.token then now()
      else v.token_updated_at end,
    last_seen = now()
  where p_update_token or v.last_seen < now() - interval '15 minutes'
    or v.last_seen < date_trunc('day', now(), 'Asia/Yangon');
end $$;
revoke all on function public.note_viewer_installation(uuid, text, boolean, text)
  from public;
grant execute on function public.note_viewer_installation(uuid, text, boolean, text)
  to anon, authenticated;

-- Server-issued installation credential for new APKs: returns a one-time
-- secret (only its hash is stored). Subject to the same creation cap.
create or replace function public.register_viewer_installation()
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  new_id uuid := gen_random_uuid();
  new_secret text := encode(extensions.gen_random_bytes(32), 'hex');
begin
  if (select count(*) from nca_private.viewer_installations
      where created_at > now() - interval '1 hour') >= 10000 then
    raise exception 'Installation rate limit' using errcode = '54000';
  end if;
  insert into nca_private.viewer_installations(id, secret_hash)
  values (new_id, encode(extensions.digest(new_secret, 'sha256'), 'hex'));
  return jsonb_build_object('installation_id', new_id, 'secret', new_secret);
end $$;
revoke all on function public.register_viewer_installation() from public;
grant execute on function public.register_viewer_installation()
  to anon, authenticated;

drop function if exists public.note_viewer_activity(uuid, text);
create function public.note_viewer_activity(
  p_installation_id uuid,
  p_app_version text,
  p_installation_secret text default null
) returns void language plpgsql security definer set search_path = ''
as $$
begin
  perform public.note_viewer_installation(
    p_installation_id, null, false, p_installation_secret);
  if p_app_version ~ '^[0-9][0-9A-Za-z.+-]{0,31}$' then
    update nca_private.viewer_installations
    set app_version = p_app_version, last_seen = now()
    where id = p_installation_id and app_version is distinct from p_app_version;
  end if;
end $$;
revoke all on function public.note_viewer_activity(uuid, text, text) from public;
grant execute on function public.note_viewer_activity(uuid, text, text)
  to anon, authenticated;

-- ---------------------------------------------------------------------------
-- Backend-16: atomic reminder/report caps (advisory lock per chat)
-- ---------------------------------------------------------------------------
create or replace function public.add_viewer_reminder(
  p_chat_id bigint, p_match_id uuid, p_due_at timestamptz)
returns text language plpgsql security definer set search_path = ''
as $$
begin
  perform pg_advisory_xact_lock(hashtextextended('reminder:' || p_chat_id::text, 0));
  if exists (select 1 from public.nca_viewer_reminders
             where chat_id = p_chat_id and match_id = p_match_id
               and delivered_at is null) then
    return 'exists';
  end if;
  if (select count(*) from public.nca_viewer_reminders
      where chat_id = p_chat_id and delivered_at is null) >= 50 then
    return 'cap';
  end if;
  insert into public.nca_viewer_reminders(chat_id, match_id, due_at)
  values (p_chat_id, p_match_id, p_due_at)
  on conflict (chat_id, match_id) do update
    set due_at = excluded.due_at, delivered_at = null, retry_after = null;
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
declare inserted_id bigint;
begin
  perform pg_advisory_xact_lock(hashtextextended('report:' || p_chat_id::text, 0));
  if (select count(*) from public.nca_viewer_reports
      where chat_id = p_chat_id
        and created_at >= now() - interval '1 hour') >= 10 then
    return 'cap';
  end if;
  insert into public.nca_viewer_reports(chat_id, channel_id, line_id)
  values (p_chat_id, p_channel_id, p_line_id)
  on conflict (chat_id, line_id, report_day) do nothing
  returning id into inserted_id;
  return case when inserted_id is null then 'duplicate' else 'ok' end;
end $$;
revoke all on function public.add_viewer_report(bigint, uuid, uuid)
  from public, anon, authenticated;
grant execute on function public.add_viewer_report(bigint, uuid, uuid)
  to service_role;

-- ---------------------------------------------------------------------------
-- Backend-14: scoped gateway secrets with dual-accept rotation.
-- Seed operationally (hashes only, never in git), e.g.:
--   insert into private.gateway_secrets(name, secret_hash, scope, key_id)
--   values ('cloudflare_playback_read', '<sha256 hex>', 'read', '2026-12'),
--          ('cloudflare_playback_write', '<sha256 hex>', 'write', '2026-12');
-- then set Worker PLAYBACK_BACKEND_SECRET=<read> and
-- PLAYBACK_BACKEND_WRITE_SECRET=<write>, verify, and delete the legacy
-- 'cloudflare_playback' row to end dual-accept.
-- ---------------------------------------------------------------------------
alter table private.gateway_secrets
  add column if not exists scope text,
  add column if not exists key_id text,
  add column if not exists expires_at timestamptz;

create or replace function private.gateway_secret_ok(p_secret text, p_scope text)
returns boolean language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1 from private.gateway_secrets s
    where s.secret_hash = encode(
            extensions.digest(coalesce(p_secret, ''), 'sha256'), 'hex')
      and (s.expires_at is null or s.expires_at > now())
      and (s.name = 'cloudflare_playback'  -- legacy dual-accept window
           or s.scope = p_scope
           or s.name = 'cloudflare_playback_' || p_scope)
  );
$$;
revoke all on function private.gateway_secret_ok(text, text)
  from public, anon, authenticated;

-- Write RPCs now require the write scope (legacy secret still accepted
-- until its row is removed).
create or replace function public.claim_imported_source_refresh(
  p_link_id uuid, p_expected_hash text, p_secret text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare result jsonb;
begin
  if not private.gateway_secret_ok(p_secret, 'write') then
    raise exception 'unauthorized gateway' using errcode = '42501';
  end if;
  update public.imported_source_lines r
    set last_attempt_at = now(), refresh_lease = gen_random_uuid()
  from public.stream_links l, public.matches m
  where r.link_id = p_link_id and l.id = r.link_id and m.id = r.match_id
    and l.is_active and m.is_active and m.is_featured
    and m.publish_state = 'published' and m.deleted_at is null
    and r.source <> 'playz' and r.config_hash = p_expected_hash
    and public.stream_configuration_hash(to_jsonb(l)) = p_expected_hash
    and (r.last_attempt_at is null
         or r.last_attempt_at < now() - interval '2 minutes')
  returning to_jsonb(r) into result;
  return result;
end $$;

create or replace function public.apply_imported_source_refresh(
  p_link_id uuid, p_expected_hash text, p_lease uuid, p_config jsonb,
  p_secret text)
returns boolean language plpgsql security definer set search_path = '' as $$
declare
  r public.imported_source_lines; l public.stream_links;
  u text; typ text; kid text; kdata text; changed boolean;
begin
  if not private.gateway_secret_ok(p_secret, 'write') then
    raise exception 'unauthorized gateway' using errcode = '42501';
  end if;
  select sl.* into l from public.stream_links sl
  join public.matches m on m.id = sl.match_id
  where sl.id = p_link_id and sl.is_active and m.is_active and m.is_featured
    and m.publish_state = 'published' and m.deleted_at is null
  for update of sl;
  if not found then return false; end if;
  select * into r from public.imported_source_lines
  where link_id = p_link_id and refresh_lease = p_lease
    and config_hash = p_expected_hash
    and last_attempt_at > now() - interval '2 minutes' for update;
  if not found
     or public.stream_configuration_hash(to_jsonb(l)) <> p_expected_hash then
    return false;
  end if;
  u := coalesce(p_config->>'url', p_config->>'stream_url');
  typ := p_config->>'stream_type';
  if u is null or typ is null
     or u !~ '^https?://[^[:space:]/@]+([/?#][^[:space:]]*)?$'
     or length(u) > 8192 or typ <> l.stream_type then
    raise exception 'Invalid renewed configuration';
  end if;
  if exists (select from jsonb_each_text(p_config)
             where key in ('referer','origin')
               and nullif(value,'') is not null
               and (value !~ '^https?://[^[:space:]/@]+([/?#][^[:space:]]*)?$'
                    or length(value) > 2048)) then
    raise exception 'Invalid renewed headers';
  end if;
  kid := case when typ = 'dash' then
    case when p_config ? 'key_id'
      then nullif(lower(replace(btrim(p_config->>'key_id'),'-','')),'')
      else l.key_id end else null end;
  kdata := case when typ = 'dash' then
    case when p_config ? 'key_data'
      then nullif(lower(replace(btrim(p_config->>'key_data'),'-','')),'')
      else l.key_data end else null end;
  if (kid is null) <> (kdata is null)
     or (kid is not null
         and (kid !~ '^[a-f0-9]{32}$' or kdata !~ '^[a-f0-9]{32}$')) then
    raise exception 'Invalid renewed key pair';
  end if;
  changed := public.stream_configuration_hash(jsonb_build_object(
    'url', u, 'stream_type', typ, 'referer', p_config->>'referer',
    'origin', p_config->>'origin', 'key_id', kid, 'key_data', kdata))
    <> p_expected_hash;
  update public.stream_links set stream_url = u,
    referer = nullif(p_config->>'referer',''),
    origin = nullif(p_config->>'origin',''),
    key_id = kid, key_data = kdata,
    expires_at = nullif(p_config->>'expires_at','')::timestamptz,
    health_status = case when changed then 'unknown' else l.health_status end,
    last_checked_at = case when changed then null else l.last_checked_at end
  where id = p_link_id returning * into l;
  update public.imported_source_lines
    set config_hash = public.stream_configuration_hash(to_jsonb(l)),
        last_resolved_at = now(), refresh_lease = null
  where link_id = p_link_id;
  return true;
end $$;
revoke all on function public.claim_imported_source_refresh(uuid, text, text),
  public.apply_imported_source_refresh(uuid, text, uuid, jsonb, text)
  from public, anon, authenticated;
grant execute on function public.claim_imported_source_refresh(uuid, text, text),
  public.apply_imported_source_refresh(uuid, text, uuid, jsonb, text)
  to anon, authenticated;

-- ---------------------------------------------------------------------------
-- Backend-32: host-only stream line summary for the system monitor
-- ---------------------------------------------------------------------------
create or replace function public.monitor_stream_line_summary()
returns jsonb language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object(
    'total', (select count(*) from public.stream_links where is_active),
    'lines', coalesce((
      select jsonb_agg(line order by line->>'last_checked_at' nulls first)
      from (
        select jsonb_build_object(
          'label', l.label,
          'stream_type', l.stream_type,
          'source_host', lower(substring(
            coalesce(nullif(case when l.use_webview then l.webview_url
                               else l.stream_url end, ''), '')
            from '^[a-zA-Z][a-zA-Z0-9+.-]*://([^/:?#]+)')),
          'health_status', l.health_status,
          'health_latency_ms', l.health_latency_ms,
          'last_checked_at', l.last_checked_at,
          'health_failure_streak', l.health_failure_streak,
          'health_total_failures', l.health_total_failures,
          'matches', jsonb_build_object(
            'home_team', m.home_team, 'away_team', m.away_team)
        ) as line
        from public.stream_links l
        left join public.matches m on m.id = l.match_id
        where l.is_active
        order by l.last_checked_at asc nulls first
        limit 500
      ) rows
    ), '[]'::jsonb));
$$;
revoke all on function public.monitor_stream_line_summary()
  from public, anon, authenticated;
grant execute on function public.monitor_stream_line_summary() to service_role;

-- ---------------------------------------------------------------------------
-- Backend-22: retention purge (installations/tokens, opens, campaigns,
-- monitor cache, admin activity) on a daily cron when pg_cron exists.
-- ---------------------------------------------------------------------------
create or replace function nca_private.purge_viewer_retention()
returns void language plpgsql security definer set search_path = ''
as $$
begin
  delete from nca_private.viewer_notification_opens o
  using public.viewer_notification_campaigns c
  where o.campaign_id = c.id and c.created_at < now() - interval '90 days';
  delete from public.viewer_notification_campaigns
    where created_at < now() - interval '365 days';
  -- Audience queries already ignore installations unseen for 180 days;
  -- delete them (and their FCM tokens) instead of retaining indefinitely.
  delete from nca_private.viewer_installations
    where last_seen < now() - interval '180 days';
  delete from public.system_monitor_cache
    where collected_at < now() - interval '7 days';
  delete from public.admin_activity_history
    where created_at < now() - interval '365 days';
end $$;
revoke all on function nca_private.purge_viewer_retention()
  from public, anon, authenticated;

do $setup$
begin
  if to_regprocedure('cron.schedule(text,text,text)') is not null then
    perform cron.schedule('nca-viewer-retention', '23 3 * * *',
      'select nca_private.purge_viewer_retention()');
  end if;
end $setup$;

notify pgrst, 'reload schema';
