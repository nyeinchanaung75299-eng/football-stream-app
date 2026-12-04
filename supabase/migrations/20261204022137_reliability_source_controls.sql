alter table public.github_source_settings
  add column priority integer not null default 0 check (priority between 0 and 100),
  add column sync_checked_at timestamptz,
  add column sync_status text check (sync_status in ('ok','empty','partial','failed')),
  add column sync_files jsonb not null default '[]'::jsonb;

create function public.commit_stream_hub_source_health(
  p_lease uuid, p_revision text, p_entries jsonb,
  p_unavailable_repositories jsonb, p_unavailable_source_files jsonb,
  p_source_results jsonb
) returns jsonb language plpgsql security invoker set search_path = ''
set statement_timeout = '45s' as $$
declare result jsonb;
begin
  result := public.commit_stream_hub_snapshot_with_file_status(
    p_lease, p_revision, p_entries, p_unavailable_repositories, p_unavailable_source_files);
  update public.github_source_settings s set sync_checked_at = clock_timestamp(),
    sync_status = status.status, sync_files = coalesce(status.files, '[]'::jsonb)
  from jsonb_to_recordset(p_source_results) status(repository text, status text, files jsonb)
  where s.enabled and s.repository = status.repository;
  return result;
end $$;

create function public.set_github_source_priority(p_repository text, p_priority integer)
returns boolean language plpgsql security invoker set search_path = '' as $$
begin
  perform 1 from public.channel_source_state where id = 'repository' for update;
  update public.github_source_settings set priority = p_priority
  where lower(repository) = lower(p_repository) and priority is distinct from p_priority;
  if not found then
    return exists(select from public.github_source_settings where lower(repository) = lower(p_repository));
  end if;
  update public.channel_source_state set lease_id = null, lease_until = null
  where id = 'repository';
  return true;
end $$;

create function public.restore_github_sources(p_entries jsonb)
returns integer language plpgsql security invoker set search_path = '' as $$
declare item record; restored integer := 0; existing public.github_source_settings;
begin
  if jsonb_typeof(p_entries) is distinct from 'array' or jsonb_array_length(p_entries) not between 1 and 20 then
    raise exception 'Invalid source backup';
  end if;
  perform pg_advisory_xact_lock(61203, 1);
  perform 1 from public.channel_source_state where id in ('darkbyte','repository') order by id for update;
  for item in select * from jsonb_to_recordset(p_entries)
    as r(repository text, format text, mapping jsonb, display_name text, enabled boolean, priority integer)
  loop
    select * into existing from public.github_source_settings where lower(repository)=lower(item.repository);
    if found then
      if not existing.built_in and (existing.format,existing.mapping) is distinct from (item.format,item.mapping) then
        update public.channel_source_catalog set event_meta=event_meta-'source_parser_version'
        where source_id='darkbyte' and is_present and event_meta->>'source_repository'=existing.repository;
        update public.github_source_settings set format=item.format,mapping=item.mapping,sync_checked_at=null,
          sync_status=null,sync_files='[]'::jsonb where repository=existing.repository;
      end if;
      update public.github_source_settings set display_name=item.display_name,priority=item.priority
      where repository=existing.repository;
      perform public.set_github_source_enabled(existing.repository,item.enabled);
    else
      if (select count(*) from public.github_source_settings)>=20 then raise exception 'Source limit reached'; end if;
      insert into public.github_source_settings(repository,format,mapping,display_name,enabled,priority)
      values(item.repository,item.format,item.mapping,item.display_name,item.enabled,item.priority);
    end if;
    restored:=restored+1;
  end loop;
  update public.channel_source_state set lease_id=null,lease_until=null,last_checked_at=clock_timestamp()
  where id in ('darkbyte','repository');
  return restored;
end $$;

revoke all on function public.commit_stream_hub_source_health(uuid,text,jsonb,jsonb,jsonb,jsonb),
  public.set_github_source_priority(text,integer), public.restore_github_sources(jsonb)
from public, anon, authenticated;
grant execute on function public.commit_stream_hub_source_health(uuid,text,jsonb,jsonb,jsonb,jsonb),
  public.set_github_source_priority(text,integer), public.restore_github_sources(jsonb)
to service_role;

-- Keep the original import RPC and response fields for older installations.
do $migration$
declare definition text;
begin
  definition := pg_get_functiondef('public.import_match_source_lines(uuid,jsonb,text,jsonb,uuid)'::regprocedure);
  if strpos(definition,'  if saved is null then'||chr(10)||'   insert into public.stream_links')=0 or strpos(definition,$old$'id',saved,'label',item->>'label'$old$)=0 then
    raise exception 'Source line result hook changed';
  end if;
  definition := regexp_replace(definition,'declare','declare was_existing boolean;','i');
  definition := replace(definition,'  if saved is null then'||chr(10)||'   insert into public.stream_links',
    '  was_existing:=saved is not null;'||chr(10)||'  if saved is null then'||chr(10)||'   insert into public.stream_links');
  execute replace(definition,$old$'id',saved,'label',item->>'label'$old$,
    $new$'id',saved,'label',item->>'label','already_present',was_existing$new$);
end
$migration$;
notify pgrst, 'reload schema';
