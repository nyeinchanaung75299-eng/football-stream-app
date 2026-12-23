-- Backend partial remainder (B-43): the in-repo maintenance cron jobs
-- from 20261222150000 silently no-op until their Vault secrets are
-- seeded, so a missing seed looked exactly like a healthy schedule.
-- Reschedule both jobs (append-only; same names/schedules) so a
-- missing secret raises a WARNING naming the seed step instead of
-- returning zero rows quietly, and add a status helper that reports
-- job/secret presence without ever returning a secret value.
-- Seeding itself stays an operator step: the values must match the
-- Edge Function secrets and are never stored in the repo.
-- ---------------------------------------------------------------------------
do $schedule$
begin
  if to_regprocedure('cron.schedule(text,text,text)') is null then
    return;
  end if;
  perform cron.schedule('nca-football-score-sync', '*/5 * * * *', $job$
    do $run$
    begin
      if not exists (select 1 from vault.decrypted_secrets
                      where name='nca_score_sync_cron') then
        raise warning 'nca-football-score-sync skipped: Vault secret '
          'nca_score_sync_cron is not seeded (see '
          'docs/BACKEND_OPS_CHECKLIST.md B-43)';
        return;
      end if;
      perform nca_private.post_edge_function(
        'football-score-sync',
        jsonb_build_object('Content-Type','application/json','x-cron-secret',
          (select decrypted_secret from vault.decrypted_secrets
            where name='nca_score_sync_cron' limit 1)),
        '{}'::jsonb, 50000);
    end
    $run$;
  $job$);
  perform cron.schedule('nca-auto-match-channels', '*/15 * * * *', $job$
    do $run$
    begin
      if not exists (select 1 from vault.decrypted_secrets
                      where name='nca_auto_match_pulse') then
        raise warning 'nca-auto-match-channels skipped: Vault secret '
          'nca_auto_match_pulse is not seeded (see '
          'docs/BACKEND_OPS_CHECKLIST.md B-43)';
        return;
      end if;
      perform nca_private.post_edge_function(
        'auto-match-channels',
        jsonb_build_object('Content-Type','application/json',
          'x-nca-auto-map-key',
          (select decrypted_secret from vault.decrypted_secrets
            where name='nca_auto_match_pulse' limit 1)),
        '{}'::jsonb, 50000);
    end
    $run$;
  $job$);
end
$schedule$;

-- Presence-only status for the ops checklist verify step. Returns no
-- secret values; restricted to service_role like other private helpers.
-- Created only where pg_cron + Vault exist (production); a bare local
-- database without those extensions must still apply this migration.
do $status$
begin
  if to_regclass('cron.job') is null
     or to_regclass('vault.decrypted_secrets') is null then
    return;
  end if;
  execute $fn$
create or replace function nca_private.maintenance_cron_status()
returns table(jobname text, schedule text, active boolean,
              vault_secret_seeded boolean)
language sql
stable
security definer
set search_path = ''
as $body$
  select expected.jobname,
         job.schedule,
         coalesce(job.active, false),
         exists (select 1 from vault.decrypted_secrets secret
                  where secret.name = expected.secret_name)
    from (values ('nca-football-score-sync', 'nca_score_sync_cron'),
                 ('nca-auto-match-channels', 'nca_auto_match_pulse'))
           as expected(jobname, secret_name)
    left join cron.job job on job.jobname = expected.jobname;
$body$;
revoke all on function nca_private.maintenance_cron_status()
  from public, anon, authenticated;
grant execute on function nca_private.maintenance_cron_status()
  to service_role;
  $fn$;
end
$status$;

notify pgrst, 'reload schema';
