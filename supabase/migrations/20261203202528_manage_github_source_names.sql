alter table public.github_source_settings
  add column display_name text check (
    display_name is null or (length(btrim(display_name)) between 1 and 60 and display_name !~ '[[:cntrl:]]')
  ),
  add column built_in boolean not null default false;

update public.github_source_settings set built_in = true
where lower(repository) in (
  'darkbyteprojects/iptv_png', 'roshavarma/cfy',
  'nehalmahamuddev/sm-iptv-category-playlists-auto-sync', 'dilzyking/allrounderlive',
  'sm-monirulislam/upcoming-and-live-sports-data', 'mdjamsad9/dudetvapi', 'sportlive18/nnn'
);

create function public.get_github_source_settings_v2()
returns table(repository text, format text, enabled boolean, entries bigint,
  last_changed_at timestamptz, display_name text, built_in boolean)
language sql stable security invoker set search_path = '' as $$
  select s.repository, c.format, c.enabled, c.entries, c.last_changed_at, s.display_name, s.built_in
  from public.get_github_source_settings() c
  join public.github_source_settings s using (repository)
  order by lower(s.repository)
$$;

create function public.rename_github_source(p_repository text, p_display_name text)
returns boolean language plpgsql security invoker set search_path = '' as $$
begin
  update public.github_source_settings set display_name = nullif(btrim(p_display_name), '')
  where lower(repository) = lower(p_repository);
  return found;
end
$$;

create function public.remove_github_source(p_repository text)
returns text language plpgsql security invoker set search_path = '' as $$
declare
  source_repository text;
  is_built_in boolean;
begin
  -- Serialize with Add. Reuse the existing disable transaction to invalidate
  -- sync leases and hide source catalog rows before removing the settings.
  perform pg_advisory_xact_lock(61203, 1);
  select repository, built_in into source_repository, is_built_in
  from public.github_source_settings where lower(repository) = lower(p_repository);
  if not found then return 'missing'; end if;
  if is_built_in then return 'built_in'; end if;

  perform public.set_github_source_enabled(source_repository, false);
  delete from public.github_source_settings where repository = source_repository;
  return 'removed';
end
$$;

grant delete on public.github_source_settings to service_role;
revoke all on function public.get_github_source_settings_v2(),
  public.rename_github_source(text,text), public.remove_github_source(text)
from public, anon, authenticated;
grant execute on function public.get_github_source_settings_v2(),
  public.rename_github_source(text,text), public.remove_github_source(text)
to service_role;

notify pgrst, 'reload schema';

alter table public.channel_source_state
  add column unavailable_source_files jsonb not null default '[]'::jsonb
  check (jsonb_typeof(unavailable_source_files) = 'array');

create function public.commit_stream_hub_snapshot_with_file_status(
  p_lease uuid, p_revision text, p_entries jsonb,
  p_unavailable_repositories jsonb, p_unavailable_source_files jsonb
)
returns jsonb language plpgsql security invoker set search_path = ''
set statement_timeout = '45s' as $$
declare result jsonb;
begin
  if jsonb_typeof(p_unavailable_source_files) is distinct from 'array'
     or jsonb_array_length(p_unavailable_source_files) > 250 then
    raise exception 'Invalid source file status';
  end if;
  result := public.commit_stream_hub_snapshot(
    p_lease, p_revision, p_entries, p_unavailable_repositories
  );
  update public.channel_source_state
  set unavailable_source_files = p_unavailable_source_files where id = 'darkbyte';
  return result;
end
$$;
revoke all on function public.commit_stream_hub_snapshot_with_file_status(uuid,text,jsonb,jsonb,jsonb)
from public, anon, authenticated;
grant execute on function public.commit_stream_hub_snapshot_with_file_status(uuid,text,jsonb,jsonb,jsonb)
to service_role;
notify pgrst, 'reload schema';
