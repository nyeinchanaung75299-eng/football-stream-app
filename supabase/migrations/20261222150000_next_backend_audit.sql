-- Next backend audit batch (B-1/B-23/B-41/B-42/B-43, B2-3/B2-4/B2-7/
-- B2-20/B2-25/B2-30). Append-only; every replaced function keeps its
-- signature and grants unless noted, so old APKs/Workers keep working
-- during the deploy window.

-- ---------------------------------------------------------------------------
-- B-1 + B-41: submit_line_report is called by the Worker with the
-- publishable key only, but execute was granted to service_role alone,
-- so every report failed. The function verifies the gateway write
-- secret internally, so anon/authenticated execute is safe. Also:
-- referenced ids must exist, target_key is derived server-side from
-- ids when present, and the global cap is counted under a global
-- advisory lock (per-reporter lock alone let parallel reporters race
-- past it). Returns 'invalid' for nonexistent targets.
-- ---------------------------------------------------------------------------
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
  derived_key text;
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
  if (p_match_id is not null and not exists
        (select 1 from public.matches where id = p_match_id))
     or (p_channel_id is not null and not exists
        (select 1 from public.channels where id = p_channel_id))
     or (p_line_id is not null and not exists
        (select 1 from public.channel_lines where id = p_line_id))
     or (p_stream_link_id is not null and not exists
        (select 1 from public.stream_links where id = p_stream_link_id)) then
    return 'invalid';
  end if;
  derived_key := case
    when p_stream_link_id is not null then 'stream:' || p_stream_link_id::text
    when p_line_id is not null then 'channel-line:' || p_line_id::text
    when p_match_id is not null then 'match:' || p_match_id::text
    when p_channel_id is not null then 'channel:' || p_channel_id::text
    else p_target_key end;
  perform pg_advisory_xact_lock(
    hashtextextended('line-report:' || p_reporter_hash, 0));
  perform pg_advisory_xact_lock(
    hashtextextended('line-report:global', 0));
  if exists (select 1 from public.nca_viewer_reports
              where reporter_hash = p_reporter_hash
                and target_key = derived_key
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
    p_reporter_hash, derived_key, p_category,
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
  from public;
grant execute on function public.submit_line_report(
  text, text, text, text, text, uuid, uuid, uuid, uuid, text, text)
  to anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- B2-25: kill-switch/banner validation. A past disabled_until silently
-- meant "already re-enabled"; banner windows could be inverted or
-- already over; missing singleton row updated nothing silently.
-- ---------------------------------------------------------------------------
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
  if coalesce(p_disabled,false) and p_disabled_until is not null
     and p_disabled_until <= now() then
    raise exception 'disabled_until must be in the future'
      using errcode = '22023';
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
  if p_starts_at is not null and p_ends_at is not null
     and p_starts_at >= p_ends_at then
    raise exception 'Banner starts_at must be before ends_at'
      using errcode = '22023';
  end if;
  if p_ends_at is not null and p_ends_at <= now() then
    raise exception 'Banner already ended' using errcode = '22023';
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
  if not found then
    raise exception 'Banner row missing' using errcode = '22023';
  end if;
  return public.get_app_controls();
end
$$;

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
  if not found then
    raise exception 'Banner row missing' using errcode = '22023';
  end if;
  return public.get_app_controls();
end
$$;

-- ---------------------------------------------------------------------------
-- B2-30: inbox representative fields come from the latest report in
-- the group, not max() across rows (which mixed source/match/line
-- from different reports).
-- ---------------------------------------------------------------------------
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
    select jsonb_agg(row order by (row->>'reports')::integer desc,
                     row->>'latest_at' desc)
    from (
      select jsonb_build_object(
        'target_key', g.target_key,
        'source', rep.source,
        'match_id', rep.match_id,
        'channel_id', rep.channel_id,
        'channel_name', c.name,
        'line_id', rep.line_id,
        'line_label', cl.label,
        'stream_link_id', rep.stream_link_id,
        'reports', g.reports,
        'reporters', g.reporters,
        'categories', g.categories,
        'latest_at', g.latest_at,
        'resolved', g.resolved
      ) as row
      from (
        select coalesce(r.target_key,
                 'channel:' || r.channel_id::text || ':' ||
                 r.line_id::text) as target_key,
          count(*) as reports,
          count(distinct coalesce(r.reporter_hash,
            'chat:' || r.chat_id::text)) as reporters,
          jsonb_build_object(
            'not_opening', count(*) filter (where r.category='not_opening'),
            'buffering', count(*) filter (where r.category='buffering'),
            'no_audio', count(*) filter (where r.category='no_audio'),
            'wrong_match', count(*) filter (where r.category='wrong_match'),
            'other', count(*) filter (where r.category is null
              or r.category='other')) as categories,
          max(r.created_at) as latest_at,
          bool_and(r.resolved_at is not null) as resolved
        from public.nca_viewer_reports r
        where r.created_at >= now() - interval '30 days'
          and (coalesce(p_include_resolved,false) or r.resolved_at is null)
        group by 1
        order by count(*) desc, max(r.created_at) desc
        limit least(greatest(coalesce(p_limit,100),1),500)
      ) g
      join lateral (
        select r2.source, r2.match_id, r2.channel_id, r2.line_id,
               r2.stream_link_id
        from public.nca_viewer_reports r2
        where coalesce(r2.target_key,
                'channel:' || r2.channel_id::text || ':' ||
                r2.line_id::text) = g.target_key
          and r2.created_at >= now() - interval '30 days'
          and (coalesce(p_include_resolved,false)
               or r2.resolved_at is null)
        order by r2.created_at desc, r2.id desc
        limit 1
      ) rep on true
      left join public.channels c on c.id = rep.channel_id
      left join public.channel_lines cl on cl.id = rep.line_id
    ) grouped), '[]'::jsonb);
end
$$;

-- ---------------------------------------------------------------------------
-- B2-4: an already-expired legacy gateway row must not be reactivatable
-- by extending its deadline.
-- ---------------------------------------------------------------------------
create or replace function public.set_gateway_legacy_deadline(p_until timestamptz)
returns timestamptz
language plpgsql security definer set search_path = ''
as $$
begin
  if p_until is null or p_until < now() + interval '1 hour' then
    raise exception 'Legacy deadline must be at least 1 hour in the future';
  end if;
  if exists (
    select 1 from private.gateway_secrets s
    where s.name = 'cloudflare_playback'
      and s.expires_at is not null and s.expires_at <= now()
  ) then
    raise exception 'Legacy gateway row already expired; refusing to '
      'reactivate it. Rotate clients to scoped secrets instead.';
  end if;
  if not exists (
    select 1 from private.gateway_secrets s
    where s.name = 'cloudflare_playback_read'
      and (s.scope is null or s.scope = 'read')
      and (s.expires_at is null or s.expires_at > p_until)
  ) or not exists (
    select 1 from private.gateway_secrets s
    where s.name = 'cloudflare_playback_write'
      and (s.scope is null or s.scope = 'write')
      and (s.expires_at is null or s.expires_at > p_until)
  ) then
    raise exception 'Seed unexpired read and write gateway rows before '
      'setting a legacy deadline';
  end if;
  update private.gateway_secrets
     set expires_at = p_until, updated_at = now()
   where name = 'cloudflare_playback';
  if not found then
    raise exception 'No legacy gateway row to expire';
  end if;
  return p_until;
end $$;

-- ---------------------------------------------------------------------------
-- B2-3: health claim returns attempts (fencing token); new 4-arg finish
-- requires the same attempts and a live lease, so a stale worker whose
-- item was re-claimed cannot finish the new attempt. Old 3-arg finish
-- stays for the deploy window. Return-type change needs drop/recreate;
-- body is the 20261222130000 body plus attempts in the result.
-- ---------------------------------------------------------------------------
drop function if exists public.claim_channel_health_items(integer);
create function public.claim_channel_health_items(p_limit integer default 24)
returns table(item_id bigint,line_id uuid,config_hash text,
              configuration jsonb,attempts integer)
language plpgsql security invoker set search_path='' as $$
begin
 with exhausted as (
  update public.channel_health_job_items i
   set status='done', lease_until=null,
       result=jsonb_build_object(
         'health_status','unknown','http_status',0,'latency_ms',0,
         'manifest_status','unavailable','segment_status','not_tested',
         'drm_status','unknown',
         'detail','Health check attempts exhausted')
   from public.channel_health_jobs j
   where j.id=i.job_id and j.status='running'
     and i.status='checking' and i.lease_until<now()
     and i.attempts>=5
   returning i.job_id
 )
 update public.channel_health_jobs j
    set updated_at=now(), status='completed'
   where j.status='running'
     and j.id in (select job_id from exhausted)
     and not exists (select 1 from public.channel_health_job_items i
                      where i.job_id=j.id and i.status<>'done');
 return query with claimed as (
  select i.id from public.channel_health_job_items i join public.channel_health_jobs j on j.id=i.job_id
  where j.status='running' and (i.status='pending' or i.status='checking' and i.lease_until<now())
  order by i.id for update of i skip locked limit least(greatest(p_limit,1),32)
 ), changed as (
  update public.channel_health_job_items i set status='checking',lease_until=now()+interval '2 minutes',attempts=i.attempts+1
  from claimed c where i.id=c.id returning i.*
 ) select i.id,i.line_id,i.config_hash,case when l.id is null then null else jsonb_build_object(
  'stream_url',l.stream_url,'stream_type',l.stream_type,'referer',l.referer,'origin',l.origin,'key_id',l.key_id,'key_data',l.key_data) end,
  i.attempts
 from changed i left join public.channel_lines l on l.id=i.line_id;
end $$;
revoke all on function public.claim_channel_health_items(integer)
  from public,anon,authenticated;
grant execute on function public.claim_channel_health_items(integer)
  to service_role;

create or replace function public.finish_channel_health_item(
  p_item bigint,p_hash text,p_result jsonb,p_attempts integer)
returns boolean
language plpgsql security invoker set search_path='' as $$
begin
 if p_attempts is not null and not exists (
   select 1 from public.channel_health_job_items
   where id=p_item and status='checking'
     and attempts=p_attempts and lease_until>now()
 ) then
   return false; -- fenced: re-claimed or lease expired
 end if;
 return public.finish_channel_health_item(p_item,p_hash,p_result);
end $$;
revoke all on function public.finish_channel_health_item(bigint,text,jsonb,integer)
  from public,anon,authenticated;
grant execute on function public.finish_channel_health_item(bigint,text,jsonb,integer)
  to service_role;

-- ---------------------------------------------------------------------------
-- B-23: atomic playback record (config-hash check + write in one
-- statement; the function previously checked then updated separately).
-- ---------------------------------------------------------------------------
create or replace function public.record_channel_playback(
  p_id uuid,p_version text,p_status text,p_device text)
returns boolean
language plpgsql security invoker set search_path='' as $$
declare updated integer;
begin
 if p_status not in ('verified','failed','unsupported') then
   raise exception 'Invalid playback status' using errcode='22023';
 end if;
 update public.channel_lines
    set playback_status=p_status,
        playback_device=left(coalesce(p_device,'Admin'),30),
        last_playback_checked_at=now()
  where id=p_id
    and public.channel_line_config_hash(id)=p_version;
 get diagnostics updated = row_count;
 return updated>0;
end $$;
revoke all on function public.record_channel_playback(uuid,text,text,text)
  from public,anon,authenticated;
grant execute on function public.record_channel_playback(uuid,text,text,text)
  to service_role;

-- ---------------------------------------------------------------------------
-- B2-7: auto-match chunk insert + provenance in one transaction.
-- ---------------------------------------------------------------------------
create or replace function public.insert_auto_match_links(p_links jsonb)
returns integer
language plpgsql security invoker set search_path='' as $$
declare inserted integer;
begin
 if jsonb_typeof(coalesce(p_links,'[]'::jsonb))<>'array'
    or jsonb_array_length(coalesce(p_links,'[]'::jsonb))>100 then
   raise exception 'Invalid auto-match link batch' using errcode='22023';
 end if;
 with src as (
   select * from jsonb_to_recordset(p_links) as x(
     match_id uuid,channel_id uuid,channel_line_id uuid,label text,
     resolution text,stream_type text,stream_url text,referer text,
     origin text,key_id text,key_data text,use_webview boolean,
     send_notification boolean,is_active boolean,sort_order integer)
 ), ins as (
   insert into public.stream_links(
     match_id,channel_id,channel_line_id,label,resolution,stream_type,
     stream_url,referer,origin,key_id,key_data,use_webview,
     send_notification,is_active,sort_order)
   select match_id,channel_id,channel_line_id,label,resolution,
     coalesce(stream_type,'auto'),stream_url,referer,origin,key_id,
     key_data,coalesce(use_webview,false),
     coalesce(send_notification,false),coalesce(is_active,true),
     coalesce(sort_order,0)
   from src
   returning id,match_id,channel_line_id
 ), prov as (
   insert into public.nca_epg_auto_stream_links(
     stream_link_id,match_id,channel_line_id)
   select id,match_id,channel_line_id from ins
   returning stream_link_id
 )
 select count(*) into inserted from ins;
 return inserted;
end $$;
revoke all on function public.insert_auto_match_links(jsonb)
  from public,anon,authenticated;
grant execute on function public.insert_auto_match_links(jsonb)
  to service_role;

-- ---------------------------------------------------------------------------
-- B2-20: imported-source refresh lease is single-use for resolving.
-- consume marks refresh_resolved_at atomically (replay within the
-- 120s window fails); the lease itself stays for the one apply step,
-- which clears it. A later claim stamps last_attempt_at newer than
-- refresh_resolved_at, so the next refresh can consume again.
-- ---------------------------------------------------------------------------
alter table public.imported_source_lines
  add column if not exists refresh_resolved_at timestamptz;

create or replace function public.consume_imported_source_refresh_lease(
  p_link_id uuid,p_lease uuid,p_secret text)
returns boolean
language plpgsql security definer set search_path='' as $$
declare updated integer;
begin
 if not (private.gateway_secret_ok(p_secret,'read')
         or private.gateway_secret_ok(p_secret,'write')) then
   raise exception 'unauthorized gateway' using errcode='42501';
 end if;
 update public.imported_source_lines
    set refresh_resolved_at=now()
  where link_id=p_link_id and refresh_lease=p_lease
    and last_attempt_at>now()-interval '2 minutes'
    and (refresh_resolved_at is null
         or refresh_resolved_at<last_attempt_at);
 get diagnostics updated = row_count;
 return updated>0;
end $$;
revoke all on function public.consume_imported_source_refresh_lease(uuid,uuid,text)
  from public;
grant execute on function public.consume_imported_source_refresh_lease(uuid,uuid,text)
  to anon,authenticated,service_role;

-- ---------------------------------------------------------------------------
-- B-42: partial indexes for the hot maintenance/feed scans.
-- ---------------------------------------------------------------------------
create index if not exists stream_links_active_expires_idx
  on public.stream_links(expires_at) where is_active;
create index if not exists stream_links_active_checked_idx
  on public.stream_links(last_checked_at) where is_active;
create index if not exists matches_featured_kickoff_idx
  on public.matches(kickoff_at)
  where is_active and publish_state='published' and is_featured;
create index if not exists channel_health_jobs_status_created_idx
  on public.channel_health_jobs(status,created_at);

-- ---------------------------------------------------------------------------
-- B-43: schedule score-sync + auto-match maintenance in-repo. Jobs are
-- no-ops until the operator seeds the Vault secrets (names below) and
-- the matching Edge secrets; see docs/BACKEND_OPS_CHECKLIST.md.
-- Unschedule any dashboard-created duplicates after seeding (leases in
-- both functions prevent double maintenance meanwhile).
-- ---------------------------------------------------------------------------
do $schedule$
begin
  if to_regprocedure('cron.schedule(text,text,text)') is null then
    return;
  end if;
  perform cron.schedule('nca-football-score-sync', '*/5 * * * *', $job$
    select nca_private.post_edge_function(
      'football-score-sync',
      jsonb_build_object('Content-Type','application/json','x-cron-secret',
        (select decrypted_secret from vault.decrypted_secrets
          where name='nca_score_sync_cron' limit 1)),
      '{}'::jsonb, 50000)
    where exists (select 1 from vault.decrypted_secrets
                   where name='nca_score_sync_cron');
  $job$);
  perform cron.schedule('nca-auto-match-channels', '*/15 * * * *', $job$
    select nca_private.post_edge_function(
      'auto-match-channels',
      jsonb_build_object('Content-Type','application/json',
        'x-nca-auto-map-key',
        (select decrypted_secret from vault.decrypted_secrets
          where name='nca_auto_match_pulse' limit 1)),
      '{}'::jsonb, 50000)
    where exists (select 1 from vault.decrypted_secrets
                   where name='nca_auto_match_pulse');
  $job$);
end
$schedule$;

notify pgrst, 'reload schema';
