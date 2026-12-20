-- BOOTSTRAP SUBSET ONLY: production state is schema.sql + every file in
-- supabase/migrations/ applied in filename order. Provisioning from this
-- file alone does not reproduce production policies/functions.
--
-- B2-30 reapply guard: never run this file again after migrations. The
-- bootstrap is_admin() below is role-only; migrations replace it with the
-- live-session check plus the anon immediate-false fast path. Reapplying
-- schema.sql on a migrated database would silently downgrade that.
do $guard$
begin
  if to_regclass('public.nca_bot_updates') is not null
     or to_regclass('nca_private.maintenance_leases') is not null
     or to_regprocedure('public.check_source_match_admin_session()') is not null
     or exists (
       select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'public' and p.proname = 'is_admin'
         and pg_get_functiondef(p.oid) like '%check_source_match_admin_session%'
     ) then
    raise exception 'schema.sql is bootstrap-only and must not be reapplied after migrations (B2-30). Restore from a production dump, or apply schema.sql once on an empty database followed by every migration in filename order.';
  end if;
end
$guard$;
create extension if not exists pgcrypto;

create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  role text not null default 'viewer' check (role in ('viewer', 'admin')),
  created_at timestamptz not null default now()
);

create table if not exists public.matches (
  id uuid primary key default gen_random_uuid(),
  league text not null,
  home_team text not null,
  away_team text not null,
  home_logo_url text,
  away_logo_url text,
  kickoff_at timestamptz not null,
  source text not null default 'manual',
  external_fixture_id bigint,
  sort_order int not null default 0,
  is_live boolean not null default false,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.stream_links (
  id uuid primary key default gen_random_uuid(),
  match_id uuid not null references public.matches(id) on delete cascade,
  label text not null default 'Main',
  resolution text,
  stream_type text not null default 'auto' check (stream_type in ('auto', 'hls', 'dash', 'flv', 'mp4')),
  stream_url text not null default '',
  referer text,
  origin text,
  key_id text,
  key_data text,
  use_webview boolean not null default false,
  webview_url text,
  send_notification boolean not null default false,
  is_active boolean not null default true,
  sort_order int not null default 0,
  created_at timestamptz not null default now()
);

-- Reusable direct HLS entries are private Admin data. They do not become
-- playable/public until the Admin app copies one into stream_links for a
-- specific match. DRM keys intentionally have no place in this table.
create table if not exists public.stream_library (
  id uuid primary key default gen_random_uuid(),
  label text not null,
  stream_type text not null default 'hls',
  stream_url text not null,
  referer text,
  origin text,
  fingerprint text generated always as (
    encode(
      extensions.digest(
        stream_url || chr(31) || coalesce(referer, '') || chr(31) ||
        coalesce(origin, ''),
        'sha256'
      ),
      'hex'
    )
  ) stored,
  created_by uuid default auth.uid() references auth.users(id) on delete set null,
  last_used_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint stream_library_label_length
    check (char_length(btrim(label)) between 1 and 120),
  constraint stream_library_hls_only check (stream_type = 'hls'),
  constraint stream_library_http_url check (
    stream_url ~ '^https?://[^[:space:]]+$'
    and char_length(stream_url) <= 8192
  ),
  constraint stream_library_referer_length check (
    referer is null
    or (referer !~ '[\r\n]' and char_length(referer) <= 2048)
  ),
  constraint stream_library_origin_length check (
    origin is null
    or (origin !~ '[\r\n]' and char_length(origin) <= 2048)
  ),
  constraint stream_library_fingerprint_unique unique (fingerprint)
);

create table if not exists public.highlights (
  id uuid primary key default gen_random_uuid(),
  title text not null,
  thumbnail_url text,
  video_url text not null,
  is_active boolean not null default true,
  sort_order int not null default 0,
  created_at timestamptz not null default now()
);

create or replace function public.is_admin()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.profiles
    where id = auth.uid() and role = 'admin'
  );
$$;

alter table public.profiles enable row level security;
alter table public.matches enable row level security;
alter table public.stream_links enable row level security;
alter table public.stream_library enable row level security;
alter table public.highlights enable row level security;

drop policy if exists "read own profile" on public.profiles;
create policy "read own profile"
on public.profiles for select
to authenticated
using (id = (select auth.uid()));

drop policy if exists "admins read all profiles" on public.profiles;
create policy "admins read all profiles"
on public.profiles for select
to authenticated
using (public.is_admin());

drop policy if exists "admins manage matches" on public.matches;
create policy "admins manage matches"
on public.matches for all
to authenticated
using (public.is_admin())
with check (public.is_admin());

drop policy if exists "public read active matches" on public.matches;
create policy "public read active matches"
on public.matches for select
to anon, authenticated
using (is_active = true or public.is_admin());

drop policy if exists "admins manage stream links" on public.stream_links;
create policy "admins manage stream links"
on public.stream_links for all
to authenticated
using (public.is_admin())
with check (public.is_admin());

-- Backend-23: stream_links contains raw URLs and ClearKey values and must
-- NEVER be readable by anon/authenticated viewers. Playback goes through
-- the gateway-secret RPCs (see migrations). Do not re-add a public policy.
drop policy if exists "public read active stream links" on public.stream_links;
revoke all on public.stream_links from public, anon;
grant select, insert, update, delete on public.stream_links to authenticated;

drop policy if exists "admins manage stream library" on public.stream_library;
create policy "admins manage stream library"
on public.stream_library for all
to authenticated
using ((select public.is_admin()))
with check ((select public.is_admin()));

revoke all on public.stream_library from public, anon, authenticated;
grant select, insert, update, delete on public.stream_library to authenticated;

drop policy if exists "admins manage highlights" on public.highlights;
create policy "admins manage highlights"
on public.highlights for all
to authenticated
using (public.is_admin())
with check (public.is_admin());

drop policy if exists "public read active highlights" on public.highlights;
create policy "public read active highlights"
on public.highlights for select
to anon, authenticated
using (is_active = true);

create or replace function public.touch_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

drop trigger if exists trg_matches_updated_at on public.matches;
create trigger trg_matches_updated_at
before update on public.matches
for each row execute function public.touch_updated_at();

drop trigger if exists trg_stream_library_updated_at on public.stream_library;
create trigger trg_stream_library_updated_at
before update on public.stream_library
for each row execute function public.touch_updated_at();

create unique index if not exists matches_external_fixture_id_unique
  on public.matches (external_fixture_id)
  where external_fixture_id is not null;

create index if not exists stream_links_match_id_idx
  on public.stream_links (match_id);

create index if not exists stream_library_recent_idx
  on public.stream_library (coalesce(last_used_at, updated_at) desc);

create index if not exists stream_library_created_by_idx
  on public.stream_library (created_by)
  where created_by is not null;

-- V7 Pro upgrade
-- Run once AFTER the older V6/V6.3 upgrades.

alter table public.matches add column if not exists publish_state text not null default 'published';
alter table public.matches add column if not exists is_featured boolean not null default true;
alter table public.matches add column if not exists home_score integer;
alter table public.matches add column if not exists away_score integer;
alter table public.matches add column if not exists status_short text not null default 'NS';
alter table public.matches add column if not exists status_elapsed integer;
alter table public.matches add column if not exists is_finished boolean not null default false;
alter table public.matches add column if not exists last_score_sync_at timestamptz;
alter table public.matches add column if not exists deleted_at timestamptz;

alter table public.matches drop constraint if exists matches_publish_state_check;
alter table public.matches add constraint matches_publish_state_check check (publish_state in ('draft','published'));

drop index if exists public.matches_external_fixture_id_unique;
create unique index if not exists matches_external_fixture_id_unique on public.matches (external_fixture_id);

alter table public.stream_links add column if not exists priority integer not null default 100;
alter table public.stream_links add column if not exists available_from timestamptz;
alter table public.stream_links add column if not exists expires_at timestamptz;
alter table public.stream_links add column if not exists health_status text not null default 'unknown';
alter table public.stream_links add column if not exists health_latency_ms integer;
alter table public.stream_links add column if not exists last_checked_at timestamptz;

alter table public.stream_links drop constraint if exists stream_links_health_status_check;
alter table public.stream_links add constraint stream_links_health_status_check check (health_status in ('unknown','healthy','slow','failed'));

drop policy if exists "public read active matches" on public.matches;
drop policy if exists "public read published matches" on public.matches;
create policy "public read published matches"
on public.matches for select
to anon, authenticated
using (((is_active = true) and (publish_state = 'published')) or public.is_admin());

do $$
begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname='supabase_realtime' and schemaname='public' and tablename='matches'
  ) then
    alter publication supabase_realtime add table public.matches;
  end if;
end $$;


-- Publish a complete replacement Big Match set atomically.
-- See supabase/migrations/20261007000000_atomic_featured_publish.sql for the full
-- implementation used in production.
