-- Audit3 B3-45/B3-46 (append-only; do not edit prior migrations).
-- B3-45: installation bucket/global-cap hardening.
create index if not exists viewer_installations_created_at_idx
  on nca_private.viewer_installations (created_at desc);
create index if not exists installation_buckets_window_idx
  on nca_private.installation_buckets (window_start);

create or replace function nca_private.installation_bucket_ok()
returns boolean language plpgsql security definer set search_path = ''
as $$
declare
  headers jsonb;
  client_ip text;
  bucket timestamptz := date_trunc('hour', now());
  current_count integer;
  global_count integer;
begin
  begin
    headers := coalesce(nullif(current_setting('request.headers', true), ''), '{}')::jsonb;
  exception when others then
    headers := '{}'::jsonb;
  end;
  -- Prefer platform headers; x-forwarded-for last hop is gateway-appended.
  -- (Worker/Vercel relays overwrite XFF with the real client IP; direct
  -- PostgREST callers still hit the global cap below.)
  client_ip := coalesce(
    nullif(headers ->> 'cf-connecting-ip', ''),
    nullif(headers ->> 'x-real-ip', ''),
    nullif(trim(split_part(coalesce(headers ->> 'x-forwarded-for', ''), ',', -1)), ''),
    'unknown');
  -- Global cap first, using the created_at index; rejected attempts do
  -- not consume per-IP bucket budget.
  select count(*) into global_count
    from nca_private.viewer_installations
   where created_at > now() - interval '1 hour';
  if global_count >= 10000 then return false; end if;
  insert into nca_private.installation_buckets(ip_hash, window_start, creations)
  values (encode(extensions.digest(client_ip, 'sha256'), 'hex'), bucket, 1)
  on conflict (ip_hash, window_start)
  do update set creations = nca_private.installation_buckets.creations + 1
  returning creations into current_count;
  if current_count > 100 then return false; end if;
  return true;
end $$;
revoke all on function nca_private.installation_bucket_ok()
  from public, anon, authenticated;

-- register_viewer_installation: global check now inside bucket function.
create or replace function public.register_viewer_installation()
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  new_id uuid := gen_random_uuid();
  new_secret text := encode(extensions.gen_random_bytes(32), 'hex');
begin
  if not nca_private.installation_bucket_ok() then
    raise exception 'Installation rate limit' using errcode = '54000';
  end if;
  insert into nca_private.viewer_installations(id, secret_hash)
  values (new_id, encode(extensions.digest(new_secret, 'sha256'), 'hex'));
  return jsonb_build_object('installation_id', new_id, 'secret', new_secret);
end $$;
revoke all on function public.register_viewer_installation() from public;
grant execute on function public.register_viewer_installation()
  to anon, authenticated;

-- Nonexistent installation: explicit no-op instead of legacy-row creation.
create or replace function public.note_viewer_activity(
  p_installation_id uuid,
  p_app_version text,
  p_installation_secret text default null
) returns void language plpgsql security definer set search_path = ''
as $$
declare
  stored_hash text;
  found_row boolean;
begin
  select secret_hash, true into stored_hash, found_row
    from nca_private.viewer_installations where id = p_installation_id;
  if not coalesce(found_row, false) then
    return; -- unknown installation: never create a legacy row here
  end if;
  if stored_hash is not null and (
      p_installation_secret is null
      or stored_hash <> encode(
        extensions.digest(p_installation_secret, 'sha256'), 'hex')) then
    raise exception 'Installation secret required' using errcode = '42501';
  end if;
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

-- B3-46: cron helper logs misconfiguration instead of silent no-op.
create table if not exists nca_private.cron_config_errors (
  id bigint generated always as identity primary key,
  path text,
  reason text not null,
  created_at timestamptz not null default now()
);
revoke all on table nca_private.cron_config_errors from public, anon, authenticated;
grant select on table nca_private.cron_config_errors to service_role;

create or replace function nca_private.post_edge_function(
  p_path text,
  p_headers jsonb,
  p_body jsonb,
  p_timeout_ms integer default 50000
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
  base_url text;
begin
  if p_path is null or p_path !~ '^[a-z0-9][a-z0-9-]{0,63}$' then
    insert into nca_private.cron_config_errors(path, reason)
    values (left(coalesce(p_path, ''), 64), 'invalid_path');
    return;
  end if;
  select functions_base_url into base_url
    from nca_private.backend_config where id = 1;
  if base_url is null then
    insert into nca_private.cron_config_errors(path, reason)
    values (p_path, 'backend_config_missing');
    return;
  end if;
  if to_regprocedure('net.http_post(text,jsonb,jsonb,jsonb,integer)') is null then
    insert into nca_private.cron_config_errors(path, reason)
    values (p_path, 'pg_net_missing');
    return;
  end if;
  perform net.http_post(
    url := base_url || '/' || p_path,
    headers := coalesce(p_headers, '{}'::jsonb),
    body := coalesce(p_body, '{}'::jsonb),
    timeout_milliseconds := least(greatest(coalesce(p_timeout_ms, 50000), 1000), 55000)
  );
end
$function$;
revoke all on function nca_private.post_edge_function(text, jsonb, jsonb, integer)
  from public, anon, authenticated;

-- Deterministic bucket cleanup + reminders every 5 minutes (due window
-- is 10 minutes before kickoff, so 5-minute cadence still lands inside
-- it; halves reminder invocations vs */2).
do $schedule$
begin
  if to_regprocedure('cron.schedule(text,text,text)') is null then
    return;
  end if;
  perform cron.schedule('nca-installation-bucket-cleanup', '17 * * * *', $job$
    delete from nca_private.installation_buckets
     where window_start < now() - interval '2 hours';
    delete from nca_private.cron_config_errors
     where created_at < now() - interval '30 days';
  $job$);
  perform cron.schedule('nca-viewer-reminders', '*/5 * * * *', $job$
    select nca_private.post_edge_function(
      'telegram-viewer',
      jsonb_build_object('Content-Type','application/json','x-nca-viewer-pulse-key',
        (select decrypted_secret from vault.decrypted_secrets
          where name = 'nca_viewer_pulse' limit 1)),
      '{}'::jsonb, 50000);
  $job$);
end
$schedule$;

notify pgrst, 'reload schema';
