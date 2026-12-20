#!/usr/bin/env bash
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/.." && pwd)"
test_container="nca-db-security-test-$$"
trap 'docker rm -f "$test_container" >/dev/null 2>&1 || true' EXIT
# Q2-17: minor-pinned image (was floating postgres:17); override only to
# test a deliberate upgrade, then update the pin in the same change.
postgres_image="${POSTGRES_TEST_IMAGE:-postgres:17.6}"
docker run --rm -d --name "$test_container" -v "$repo_root:/nca-repo:ro" -e POSTGRES_PASSWORD=local-test-only "$postgres_image" -c wal_level=logical >/dev/null
ready=0
for attempt in {1..60}; do
  if docker exec "$test_container" pg_isready -h 127.0.0.1 -U postgres >/dev/null 2>&1; then ready=1; break; fi
  sleep 1
done
if [ "$ready" != 1 ]; then
  echo "Postgres test container ($postgres_image) did not become ready in 60s." >&2
  docker logs "$test_container" >&2 || true
  exit 1
fi
docker exec "$test_container" createdb -U postgres nca_security_test
run_sql() { docker exec -i -w /nca-repo/scripts "$test_container" psql -X -q -v ON_ERROR_STOP=1 -U postgres -d nca_security_test "$@"; }
run_sql <<'SQL'
create role anon nologin;
create role authenticated nologin;
create role service_role nologin bypassrls;
create schema auth;
create schema extensions;
create extension pgcrypto with schema extensions;
create table auth.users(
  id uuid primary key,
  deleted_at timestamptz,
  banned_until timestamptz,
  is_anonymous boolean not null default false
);
create table auth.sessions(
  id uuid primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  not_after timestamptz
);
-- Existing fixtures identify accounts by subject. Give each one a separate
-- disposable session, while still accepting explicit JWT claims in tests.
create function auth.create_fixture_session() returns trigger language plpgsql as $$
begin
  insert into auth.sessions(id, user_id)
    values (md5('nca-test-session:' || new.id::text)::uuid, new.id);
  return new;
end;
$$;
create trigger test_session_after_user_insert after insert on auth.users
  for each row execute function auth.create_fixture_session();
create function auth.jwt() returns jsonb language sql stable set search_path='' as $$
  select coalesce(
    nullif(current_setting('request.jwt.claims', true), '')::jsonb,
    jsonb_strip_nulls(jsonb_build_object(
      'sub', nullif(current_setting('request.jwt.claim.sub', true), ''),
      'session_id', md5('nca-test-session:' || nullif(current_setting('request.jwt.claim.sub', true), ''))::uuid))
  );
$$;
create function auth.uid() returns uuid language sql stable set search_path='' as $$
  select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid;
$$;
grant usage on schema public, auth to anon, authenticated, service_role;
grant execute on function auth.uid(), auth.jwt() to anon, authenticated, service_role;
alter default privileges in schema public grant all on tables to anon, authenticated, service_role;
create publication supabase_realtime;
SQL
run_sql < "$repo_root/supabase/schema.sql"
# Replay all historical migrations in filename order, just like the CLI.
for migration in "$repo_root"/supabase/migrations/*.sql; do
  run_sql --single-transaction < "$migration"
done
run_sql < "$repo_root/scripts/test_database_security.sql"
run_sql < "$repo_root/scripts/test_channel_station_names.sql"
run_sql < "$repo_root/scripts/test_channel_logo_sync.sql"
run_sql < "$repo_root/scripts/test_channel_permanent_delete.sql"

run_sql < "$repo_root/scripts/test_repository_match_publish.sql"

run_sql < "$repo_root/scripts/test_atomic_channel_editor.sql"

run_sql < "$repo_root/scripts/test_source_import_workflows.sql"

run_sql < "$repo_root/scripts/test_repository_snapshot_removals.sql"
run_sql < "$repo_root/scripts/test_repository_partial_imports.sql"
run_sql < "$repo_root/scripts/test_four_github_sources.sql"
run_sql < "$repo_root/scripts/test_admin_github_sources.sql"
run_sql < "$repo_root/scripts/test_metadata_only_match_import.sql"
run_sql < "$repo_root/scripts/test_stream_hub_pipeline.sql"

run_sql < "$repo_root/scripts/test_stream_hub_commit_budget.sql"

run_sql < "$repo_root/scripts/test_managed_highlights_and_combat.sql"

run_sql < "$repo_root/scripts/test_viewer_notifications.sql"
