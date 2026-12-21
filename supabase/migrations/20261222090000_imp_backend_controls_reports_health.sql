-- Improvements backend batch: F#75/#89 in-app line reports + Admin inbox,
-- F#99 source kill switch, F#100 announcement banner, B3-25 gateway verify
-- RPC for highlights, and the TV Channel Health scan fix.
--
-- Health root cause (live, 2026-12-21): start_job returned 500
-- ("permission denied for schema nca_private"). The audit2 cron-config
-- migration moved request_channel_health_worker() onto
-- nca_private.post_edge_function(), but that function/schema were never
-- granted to service_role, which is the role the stream-health Edge
-- Function calls start_channel_health_job() as. The kick exception rolled
-- back the whole job insert, so no scan could start (396 channels stale,
-- last completed scan 2026-11-21). Cron recovery runs as postgres, which
-- is why it never hit the same error.

-- ---------------------------------------------------------------------------
-- 1. Channel health: definer kick + non-fatal kick + scheduled auto scan.
-- ---------------------------------------------------------------------------
-- SECURITY DEFINER (owner = migration role): the kick reads the Vault
-- pulse secret and calls the generic post_edge_function helper, neither of
-- which service_role may touch directly. Execute stays service_role-only,
-- so the only caller path is the stream-health Edge Function / cron.
create or replace function public.request_channel_health_worker()
returns void
language plpgsql
security definer
set search_path = ''
as $function$
begin
  if to_regclass('vault.decrypted_secrets') is null then
    return;
  end if;
  perform nca_private.post_edge_function(
    'stream-health',
    jsonb_build_object(
      'Content-Type', 'application/json',
      'x-nca-channel-source-key',
      (select decrypted_secret from vault.decrypted_secrets
        where name = 'nca_darkbyte_channel_source_pulse' limit 1)
    ),
    '{"action":"work"}'::jsonb,
    50000
  );
end
$function$;
revoke all on function public.request_channel_health_worker()
  from public, anon, authenticated;
grant execute on function public.request_channel_health_worker()
  to service_role;

-- A failed worker kick must never roll back job creation again: the
-- 2-minute recovery cron re-kicks any running job, so starting the job is
-- the durable step and the kick is only a latency optimisation.
create or replace function public.start_channel_health_job(p_mode text default 'all')
returns uuid
language plpgsql
security invoker
set search_path = ''
as $function$
declare job uuid;
begin
  if p_mode not in ('all','failed','unverified') then
    raise exception 'Invalid scan mode';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('nca-channel-health-job',0));
  select id into job from public.channel_health_jobs
   where status in ('running','paused') order by created_at desc limit 1;
  if job is not null then return job; end if;
  insert into public.channel_health_jobs(mode) values(p_mode) returning id into job;
  insert into public.channel_health_job_items(job_id,line_id,config_hash)
   select job,l.id,public.channel_line_config_hash(l.id)
     from public.channel_lines l join public.channels c on c.id=l.channel_id
    where l.is_active and c.is_active and (p_mode='all'
       or p_mode='failed' and (l.health_status='failed'
          or l.playback_status='failed' or l.segment_status='failed'
          or l.manifest_status='invalid')
       or p_mode='unverified' and (l.last_checked_at is null
          or l.health_status='unknown'));
  if not found then
    update public.channel_health_jobs set status='completed' where id=job;
  else
    begin
      perform public.request_channel_health_worker();
    exception when others then
      -- Recovery cron (*/2) starts the worker; never lose the job.
      null;
    end;
  end if;
  return job;
end
$function$;
revoke all on function public.start_channel_health_job(text)
  from public, anon, authenticated;
grant execute on function public.start_channel_health_job(text)
  to service_role;

-- Admin UI marks a channel stale after 2 hours without a probe, but no
-- automatic scan existed: health only refreshed when an admin manually
-- started one. Schedule a full scan every 2 hours (start is idempotent
-- while a job is running/paused) and prune finished jobs older than
-- 30 days so job/items do not grow without bound.
do $schedule$
begin
  if to_regprocedure('cron.schedule(text,text,text)') is not null then
    perform cron.schedule('nca-channel-health-auto', '7 */2 * * *', $job$
      delete from public.channel_health_jobs
       where status in ('completed','cancelled')
         and created_at < now() - interval '30 days';
      select public.start_channel_health_job('all');
    $job$);
  end if;
end
$schedule$;

-- ---------------------------------------------------------------------------
-- 2. B3-25: service-role-only gateway verification for Edge Functions.
--    Lets public-highlights tell a Worker call (raw lines, which the
--    Worker immediately re-wraps in protected /p/ sessions) from a direct
--    anonymous call (stripped lines) without a new shared secret.
-- ---------------------------------------------------------------------------
create or replace function public.verify_gateway_secret(
  p_secret text, p_scope text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select private.gateway_secret_ok(p_secret, p_scope);
$$;
revoke all on function public.verify_gateway_secret(text, text)
  from public, anon, authenticated;
grant execute on function public.verify_gateway_secret(text, text)
  to service_role;

-- ---------------------------------------------------------------------------
-- 3. F#99 kill switch + F#100 announcement banner (server controls).
-- ---------------------------------------------------------------------------
create table if not exists public.nca_source_kill_switches (
  source text primary key check (source in
    ('soco','yyzb','cola','fawa','arena','repository','highlights')),
  disabled boolean not null default false,
  reason_my text check (reason_my is null or length(reason_my) <= 300),
  reason_en text check (reason_en is null or length(reason_en) <= 300),
  disabled_until timestamptz,
  updated_at timestamptz not null default now(),
  updated_by uuid
);
insert into public.nca_source_kill_switches(source) values
  ('soco'),('yyzb'),('cola'),('fawa'),('arena'),('repository'),('highlights')
on conflict (source) do nothing;
alter table public.nca_source_kill_switches enable row level security;
revoke all on public.nca_source_kill_switches from public, anon, authenticated;
grant select on public.nca_source_kill_switches to authenticated;
grant all on public.nca_source_kill_switches to service_role;
drop policy if exists "Admins read kill switches"
  on public.nca_source_kill_switches;
create policy "Admins read kill switches"
  on public.nca_source_kill_switches for select to authenticated
  using ((select public.is_admin()));

create table if not exists public.nca_announcement_banner (
  id integer primary key check (id = 1),
  banner_id uuid not null default gen_random_uuid(),
  message_my text check (message_my is null or length(message_my) <= 500),
  message_en text check (message_en is null or length(message_en) <= 500),
  level text not null default 'info'
    check (level in ('info','warning','maintenance')),
  starts_at timestamptz,
  ends_at timestamptz,
  dismissible boolean not null default true,
  updated_at timestamptz not null default now(),
  updated_by uuid,
  check (ends_at is null or starts_at is null or ends_at > starts_at)
);
insert into public.nca_announcement_banner(id) values (1)
on conflict (id) do nothing;
alter table public.nca_announcement_banner enable row level security;
revoke all on public.nca_announcement_banner from public, anon, authenticated;
grant select on public.nca_announcement_banner to authenticated;
grant all on public.nca_announcement_banner to service_role;
drop policy if exists "Admins read announcement banner"
  on public.nca_announcement_banner;
create policy "Admins read announcement banner"
  on public.nca_announcement_banner for select to authenticated
  using ((select public.is_admin()));

-- Public read model for the Worker /app-config route. Expired kill
-- switches and out-of-window banners collapse to inactive here so every
-- client sees the same answer; no admin identity is exposed.
create or replace function public.get_app_controls()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'kill_switches', coalesce((
      select jsonb_object_agg(s.source, jsonb_build_object(
        'disabled', s.disabled
          and (s.disabled_until is null or s.disabled_until > now()),
        'reason_my', case when s.disabled
          and (s.disabled_until is null or s.disabled_until > now())
          then s.reason_my end,
        'reason_en', case when s.disabled
          and (s.disabled_until is null or s.disabled_until > now())
          then s.reason_en end,
        'disabled_until', case when s.disabled
          and (s.disabled_until is null or s.disabled_until > now())
          then s.disabled_until end))
      from public.nca_source_kill_switches s), '{}'::jsonb),
    'banner', (
      select case
        when b.message_my is null and b.message_en is null then null
        when b.starts_at is not null and b.starts_at > now() then null
        when b.ends_at is not null and b.ends_at <= now() then null
        else jsonb_build_object(
          'id', b.banner_id,
          'message_my', b.message_my,
          'message_en', b.message_en,
          'level', b.level,
          'starts_at', b.starts_at,
          'ends_at', b.ends_at,
          'dismissible', b.dismissible)
        end
      from public.nca_announcement_banner b where b.id = 1),
    'generated_at', now());
$$;
revoke all on function public.get_app_controls() from public;
grant execute on function public.get_app_controls()
  to anon, authenticated, service_role;

create or replace function public.set_source_kill_switch(
  p_source text, p_disabled boolean,
  p_reason_my text default null, p_reason_en text default null,
  p_disabled_until timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.is_admin() then
    raise exception 'Admin access required' using errcode = '42501';
  end if;
  update public.nca_source_kill_switches set
    disabled = coalesce(p_disabled, false),
    reason_my = left(nullif(trim(coalesce(p_reason_my,'')),''), 300),
    reason_en = left(nullif(trim(coalesce(p_reason_en,'')),''), 300),
    disabled_until = case when coalesce(p_disabled,false)
      then p_disabled_until end,
    updated_at = now()
  where source = p_source;
  if not found then
    raise exception 'Unknown source' using errcode = '22023';
  end if;
  return public.get_app_controls();
end
$$;
revoke all on function public.set_source_kill_switch(
  text, boolean, text, text, timestamptz) from public, anon;
grant execute on function public.set_source_kill_switch(
  text, boolean, text, text, timestamptz) to authenticated, service_role;

create or replace function public.set_announcement_banner(
  p_message_my text default null, p_message_en text default null,
  p_level text default 'info',
  p_starts_at timestamptz default null,
  p_ends_at timestamptz default null,
  p_dismissible boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.is_admin() then
    raise exception 'Admin access required' using errcode = '42501';
  end if;
  if nullif(trim(coalesce(p_message_my,'')),'') is null
     and nullif(trim(coalesce(p_message_en,'')),'') is null then
    raise exception 'Banner message required' using errcode = '22023';
  end if;
  if coalesce(p_level,'info') not in ('info','warning','maintenance') then
    raise exception 'Invalid banner level' using errcode = '22023';
  end if;
  update public.nca_announcement_banner set
    banner_id = gen_random_uuid(),
    message_my = left(nullif(trim(coalesce(p_message_my,'')),''), 500),
    message_en = left(nullif(trim(coalesce(p_message_en,'')),''), 500),
    level = coalesce(p_level,'info'),
    starts_at = p_starts_at,
    ends_at = p_ends_at,
    dismissible = coalesce(p_dismissible, true),
    updated_at = now()
  where id = 1;
  return public.get_app_controls();
end
$$;
revoke all on function public.set_announcement_banner(
  text, text, text, timestamptz, timestamptz, boolean) from public, anon;
grant execute on function public.set_announcement_banner(
  text, text, text, timestamptz, timestamptz, boolean)
  to authenticated, service_role;

create or replace function public.clear_announcement_banner()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.is_admin() then
    raise exception 'Admin access required' using errcode = '42501';
  end if;
  update public.nca_announcement_banner set
    banner_id = gen_random_uuid(),
    message_my = null, message_en = null,
    starts_at = null, ends_at = null, updated_at = now()
  where id = 1;
  return public.get_app_controls();
end
$$;
revoke all on function public.clear_announcement_banner() from public, anon;
grant execute on function public.clear_announcement_banner()
  to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 4. F#75 in-app broken-line reports + F#89 Admin inbox.
--    Extends the Telegram report table instead of forking a second one:
--    app reports carry a hashed reporter identity (never a raw device id
--    or IP), a category, and a generic target (match/channel/source line)
--    because player lines are not always channel_lines rows.
-- ---------------------------------------------------------------------------
alter table public.nca_viewer_reports
  alter column chat_id drop not null,
  alter column channel_id drop not null,
  alter column line_id drop not null,
  add column if not exists source text
    check (source is null or source in
      ('live','channels','soco','yyzb','cola','fawa','arena',
       'repository','highlights','telegram')),
  add column if not exists match_id uuid
    references public.matches(id) on delete set null,
  add column if not exists stream_link_id uuid
    references public.stream_links(id) on delete set null,
  add column if not exists target_key text
    check (target_key is null or length(target_key) <= 200),
  add column if not exists category text
    check (category is null or category in
      ('not_opening','buffering','no_audio','wrong_match','other')),
  add column if not exists reporter_hash text
    check (reporter_hash is null or reporter_hash ~ '^[a-f0-9]{64}$'),
  add column if not exists app_version text
    check (app_version is null or length(app_version) <= 32),
  add column if not exists route text
    check (route is null or route in ('cloudflare','vercel','direct')),
  add column if not exists resolved_at timestamptz,
  add column if not exists resolution_note text
    check (resolution_note is null or length(resolution_note) <= 300);
create unique index if not exists nca_viewer_reports_app_dedup_idx
  on public.nca_viewer_reports(reporter_hash, target_key, report_day)
  where reporter_hash is not null and target_key is not null;
create index if not exists nca_viewer_reports_inbox_idx
  on public.nca_viewer_reports(resolved_at, created_at desc);
create index if not exists nca_viewer_reports_target_idx
  on public.nca_viewer_reports(target_key, created_at desc)
  where target_key is not null;

-- Called only by the Worker (gateway secret verified here, so a direct
-- PostgREST caller cannot forge reporter hashes or bypass Worker limits).
-- Returns ok / duplicate / cap / global_cap like the Telegram RPC.
create or replace function public.submit_line_report(
  p_secret text,
  p_reporter_hash text,
  p_target_key text,
  p_category text,
  p_source text default null,
  p_match_id uuid default null,
  p_channel_id uuid default null,
  p_line_id uuid default null,
  p_stream_link_id uuid default null,
  p_app_version text default null,
  p_route text default null)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  inserted_id bigint;
  today date := (now() at time zone 'Asia/Yangon')::date;
begin
  if not private.gateway_secret_ok(p_secret, 'write') then
    raise exception 'unauthorized gateway' using errcode = '42501';
  end if;
  if coalesce(p_reporter_hash,'') !~ '^[a-f0-9]{64}$'
     or length(coalesce(p_target_key,'')) not between 1 and 200
     or coalesce(p_category,'') not in
        ('not_opening','buffering','no_audio','wrong_match','other') then
    raise exception 'Invalid report' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(
    hashtextextended('line-report:' || p_reporter_hash, 0));
  if exists (select 1 from public.nca_viewer_reports
              where reporter_hash = p_reporter_hash
                and target_key = p_target_key
                and report_day = today) then
    return 'duplicate';
  end if;
  if (select count(*) from public.nca_viewer_reports
       where reporter_hash = p_reporter_hash
         and created_at >= now() - interval '1 hour') >= 10 then
    return 'cap';
  end if;
  if (select count(*) from public.nca_viewer_reports
       where created_at >= now() - interval '1 hour') >= 1000 then
    return 'global_cap';
  end if;
  insert into public.nca_viewer_reports(
    reporter_hash, target_key, category, source, match_id, channel_id,
    line_id, stream_link_id, app_version, route, report_day)
  values (
    p_reporter_hash, p_target_key, p_category,
    case when p_source in ('live','channels','soco','yyzb','cola','fawa',
      'arena','repository','highlights') then p_source end,
    p_match_id, p_channel_id, p_line_id, p_stream_link_id,
    left(nullif(trim(coalesce(p_app_version,'')),''), 32),
    case when p_route in ('cloudflare','vercel','direct')
      then p_route end,
    today)
  on conflict (reporter_hash, target_key, report_day)
    where reporter_hash is not null and target_key is not null
  do nothing
  returning id into inserted_id;
  return case when inserted_id is null then 'duplicate' else 'ok' end;
end
$$;
revoke all on function public.submit_line_report(
  text, text, text, text, text, uuid, uuid, uuid, uuid, text, text)
  from public, anon, authenticated;
grant execute on function public.submit_line_report(
  text, text, text, text, text, uuid, uuid, uuid, uuid, text, text)
  to service_role;

-- F#89 inbox: unresolved reports grouped by target, most-reported first,
-- with category split and latest report time. Admin session required;
-- reporter hashes/chat ids are never returned.
create or replace function public.admin_line_report_inbox(
  p_limit integer default 100, p_include_resolved boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.is_admin() then
    raise exception 'Admin access required' using errcode = '42501';
  end if;
  return coalesce((
    select jsonb_agg(row order by (row->>'reports')::integer desc, row->>'latest_at' desc)
    from (
      select jsonb_build_object(
        'target_key', coalesce(r.target_key,
          'channel:' || r.channel_id::text || ':' || r.line_id::text),
        'source', max(r.source),
        'match_id', max(r.match_id::text),
        'channel_id', max(r.channel_id::text),
        'channel_name', max(c.name),
        'line_id', max(r.line_id::text),
        'line_label', max(cl.label),
        'stream_link_id', max(r.stream_link_id::text),
        'reports', count(*),
        'reporters', count(distinct coalesce(r.reporter_hash,
          'chat:' || r.chat_id::text)),
        'categories', jsonb_build_object(
          'not_opening', count(*) filter (where r.category='not_opening'),
          'buffering', count(*) filter (where r.category='buffering'),
          'no_audio', count(*) filter (where r.category='no_audio'),
          'wrong_match', count(*) filter (where r.category='wrong_match'),
          'other', count(*) filter (where r.category is null
            or r.category='other')),
        'latest_at', max(r.created_at),
        'resolved', bool_and(r.resolved_at is not null)
      ) as row
      from public.nca_viewer_reports r
      left join public.channels c on c.id = r.channel_id
      left join public.channel_lines cl on cl.id = r.line_id
      where r.created_at >= now() - interval '30 days'
        and (coalesce(p_include_resolved,false) or r.resolved_at is null)
      group by coalesce(r.target_key,
        'channel:' || r.channel_id::text || ':' || r.line_id::text)
      order by count(*) desc, max(r.created_at) desc
      limit least(greatest(coalesce(p_limit,100),1),500)
    ) grouped), '[]'::jsonb);
end
$$;
revoke all on function public.admin_line_report_inbox(integer, boolean)
  from public, anon;
grant execute on function public.admin_line_report_inbox(integer, boolean)
  to authenticated, service_role;

create or replace function public.resolve_line_reports(
  p_target_key text, p_note text default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare resolved integer;
begin
  if not public.is_admin() then
    raise exception 'Admin access required' using errcode = '42501';
  end if;
  update public.nca_viewer_reports set
    resolved_at = now(),
    resolution_note = left(nullif(trim(coalesce(p_note,'')),''), 300)
  where resolved_at is null
    and coalesce(target_key,
      'channel:' || channel_id::text || ':' || line_id::text)
        = p_target_key;
  get diagnostics resolved = row_count;
  return resolved;
end
$$;
revoke all on function public.resolve_line_reports(text, text)
  from public, anon;
grant execute on function public.resolve_line_reports(text, text)
  to authenticated, service_role;

notify pgrst, 'reload schema';
