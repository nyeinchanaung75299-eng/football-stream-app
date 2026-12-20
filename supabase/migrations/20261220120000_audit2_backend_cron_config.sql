-- Audit2 B2-30/B2-31: parameterize cron Edge Function URLs and reduce
-- steady-state cron frequency.
--
-- Restore/provisioning order (B2-30): apply supabase/schema.sql ONCE on an
-- empty database, then every migration in filename order. schema.sql now
-- refuses reapply after migrations so it cannot downgrade is_admin().
-- A production restore should still prefer a real pg_dump; migrations
-- alone assume the schema.sql bootstrap objects.
--
-- Cron URL (B2-31): older migrations hardcoded the production project URL
-- in cron job commands, so applying them to a fresh/customer project
-- scheduled calls to production. Jobs rescheduled below call
-- nca_private.post_edge_function(), which reads the base URL from
-- nca_private.backend_config. This migration seeds that row from an
-- existing cron job command when one is present (production upgrade path,
-- no behaviour change). On a fresh/customer project the operator MUST set
-- the row to their own project before enabling the jobs:
--   update nca_private.backend_config
--      set functions_base_url = 'https://<project-ref>.supabase.co/functions/v1'
--    where id = 1;
-- Until then post_edge_function() is a no-op instead of calling another
-- project's functions. Note older migrations in a fresh replay still
-- create the original hardcoded jobs before this migration reschedules
-- them; do not leave a fresh project running between those steps.

create schema if not exists nca_private;

create table if not exists nca_private.backend_config (
  id integer primary key check (id = 1),
  functions_base_url text check (
    functions_base_url is null
    or functions_base_url ~ '^https://[a-z0-9-]+\.supabase\.co/functions/v1$'
  ),
  updated_at timestamptz not null default now()
);
revoke all on table nca_private.backend_config from public, anon, authenticated;
grant select, update on table nca_private.backend_config to service_role;

insert into nca_private.backend_config (id, functions_base_url)
values (1, null)
on conflict (id) do nothing;

-- Seed from an existing scheduled job on the production upgrade path only.
do $seed$
declare
  existing_url text;
begin
  if to_regclass('cron.job') is not null then
    execute $q$
      select (regexp_match(command, '(https://[a-z0-9-]+\.supabase\.co/functions/v1)'))[1]
        from cron.job
       where command like '%/functions/v1/%'
       limit 1
    $q$ into existing_url;
    if existing_url is not null then
      update nca_private.backend_config
         set functions_base_url = existing_url, updated_at = now()
       where id = 1 and functions_base_url is null;
    end if;
  end if;
end
$seed$;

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
    return;
  end if;
  select functions_base_url into base_url
    from nca_private.backend_config where id = 1;
  if base_url is null then
    -- Fresh/customer project not configured yet: never call production.
    return;
  end if;
  if to_regprocedure('net.http_post(text,jsonb,jsonb,jsonb,integer)') is null then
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

-- request_channel_health_worker() also hardcoded the production URL.
create or replace function public.request_channel_health_worker()
returns void
language plpgsql
security invoker
set search_path = ''
as $function$
begin
  if to_regclass('vault.decrypted_secrets') is null then
    return;
  end if;
  if not has_table_privilege(current_user, 'vault.decrypted_secrets', 'select') then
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
grant execute on function public.request_channel_health_worker() to service_role;

-- Reschedule known jobs through the parameterized helper and reduce
-- frequency where the product allows (B2-31): source syncs every 10
-- minutes instead of 5 (unchanged catalogues already short-circuit in
-- the function), reminders every 2 minutes instead of 1 (due window is
-- 10 minutes before kickoff), health recovery every 2 minutes (it only
-- calls the Edge Function while a health job is running).
do $schedule$
begin
  if to_regprocedure('cron.schedule(text,text,text)') is null then
    return;
  end if;

  perform cron.schedule('nca-viewer-reminders', '*/2 * * * *', $job$
    select nca_private.post_edge_function(
      'telegram-viewer',
      jsonb_build_object('Content-Type','application/json','x-nca-viewer-pulse-key',
        (select decrypted_secret from vault.decrypted_secrets
          where name = 'nca_viewer_pulse' limit 1)),
      '{}'::jsonb, 50000);
  $job$);

  perform cron.schedule('nca-darkbyte-channel-source', '*/10 * * * *', $job$
    select nca_private.post_edge_function(
      'channel-source-sync',
      jsonb_build_object('Content-Type','application/json','x-nca-channel-source-key',
        (select decrypted_secret from vault.decrypted_secrets
          where name = 'nca_darkbyte_channel_source_pulse' limit 1)),
      '{"action":"sync"}'::jsonb, 45000);
  $job$);

  perform cron.schedule('nca-livetv-sports-source', '2-59/10 * * * *', $job$
    select nca_private.post_edge_function(
      'channel-source-sync',
      jsonb_build_object('Content-Type','application/json','x-nca-channel-source-key',
        (select decrypted_secret from vault.decrypted_secrets
          where name = 'nca_darkbyte_channel_source_pulse' limit 1)),
      '{"action":"sync","source":"livetv"}'::jsonb, 50000);
  $job$);

  perform cron.schedule('nca-repository-matches', '1-59/10 * * * *', $job$
    select nca_private.post_edge_function(
      'channel-source-sync',
      jsonb_build_object('Content-Type','application/json','x-nca-channel-source-key',
        (select decrypted_secret from vault.decrypted_secrets
          where name = 'nca_darkbyte_channel_source_pulse' limit 1)),
      '{"action":"sync","source":"repository"}'::jsonb, 55000);
  $job$);

  perform cron.schedule('nca-repository-channel-updates', '41 * * * *', $job$
    select nca_private.post_edge_function(
      'channel-source-sync',
      jsonb_build_object('Content-Type','application/json','x-nca-channel-source-key',
        (select decrypted_secret from vault.decrypted_secrets
          where name = 'nca_darkbyte_channel_source_pulse' limit 1)),
      '{"action":"sync","source":"repository-imports"}'::jsonb, 55000);
  $job$);

  perform cron.schedule('nca-channel-health-recovery', '*/2 * * * *', $job$
    select public.request_channel_health_worker()
     where exists (select from public.channel_health_jobs where status = 'running');
  $job$);
end
$schedule$;

notify pgrst, 'reload schema';
