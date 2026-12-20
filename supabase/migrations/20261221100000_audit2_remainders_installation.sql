-- B2-06 remainder: bucketed installation creation + activity secret.
-- Old APK compat: legacy secret-null rows keep UUID-only activity;
-- rows registered with a secret must present it for activity/version.
create table if not exists nca_private.installation_buckets (
  ip_hash text not null,
  window_start timestamptz not null,
  creations integer not null default 0,
  primary key (ip_hash, window_start)
);
alter table nca_private.installation_buckets enable row level security;
revoke all on nca_private.installation_buckets from public, anon, authenticated;

create or replace function nca_private.installation_bucket_ok()
returns boolean language plpgsql security definer set search_path = ''
as $$
declare
  headers jsonb;
  client_ip text;
  bucket timestamptz := date_trunc('hour', now());
  current_count integer;
begin
  begin
    headers := coalesce(nullif(current_setting('request.headers', true), ''), '{}')::jsonb;
  exception when others then
    headers := '{}'::jsonb;
  end;
  -- PostgREST sits behind Supabase's gateway; x-forwarded-for's first
  -- hop is the client as seen by the gateway. Missing header (direct
  -- DB/cron callers) shares one bucket and still hits the global cap.
  client_ip := coalesce(
    nullif(split_part(coalesce(headers ->> 'x-forwarded-for', ''), ',', 1), ''),
    'unknown');
  insert into nca_private.installation_buckets(ip_hash, window_start, creations)
  values (encode(extensions.digest(client_ip, 'sha256'), 'hex'), bucket, 1)
  on conflict (ip_hash, window_start)
  do update set creations = nca_private.installation_buckets.creations + 1
  returning creations into current_count;
  -- Carrier-NAT friendly: 100 new installations/hour/IP. One source
  -- can no longer fill the 10,000/hour global cap alone.
  if current_count > 100 then return false; end if;
  if random() < 0.01 then
    delete from nca_private.installation_buckets
      where window_start < now() - interval '2 hours';
  end if;
  return true;
end $$;
revoke all on function nca_private.installation_bucket_ok()
  from public, anon, authenticated;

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

-- Activity/version spoofing: a registered installation must present
-- its secret; legacy secret-null rows (old APKs) are unchanged.
create or replace function public.note_viewer_activity(
  p_installation_id uuid,
  p_app_version text,
  p_installation_secret text default null
) returns void language plpgsql security definer set search_path = ''
as $$
declare
  stored_hash text;
begin
  select secret_hash into stored_hash
    from nca_private.viewer_installations where id = p_installation_id;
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

-- Cap saturation visibility for monitor/admin (alerting hook, B2-06).
create or replace function public.installation_cap_status()
returns jsonb language sql security definer set search_path = ''
as $$
  select jsonb_build_object(
    'created_last_hour', (select count(*) from nca_private.viewer_installations
      where created_at > now() - interval '1 hour'),
    'global_cap_per_hour', 10000,
    'buckets_last_hour', (select count(*) from nca_private.installation_buckets
      where window_start >= date_trunc('hour', now())),
    'max_bucket_creations', coalesce((select max(creations)
      from nca_private.installation_buckets
      where window_start >= date_trunc('hour', now())), 0))
$$;
revoke all on function public.installation_cap_status()
  from public, anon, authenticated;
grant execute on function public.installation_cap_status() to service_role;
