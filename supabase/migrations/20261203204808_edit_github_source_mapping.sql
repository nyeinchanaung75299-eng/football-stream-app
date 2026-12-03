create function public.update_github_source_mapping(p_repository text, p_mapping jsonb)
returns boolean language plpgsql security invoker set search_path = '' as $$
declare saved_repository text;
begin
  if jsonb_typeof(p_mapping) is distinct from 'object' then
    raise exception 'Invalid GitHub source mapping';
  end if;
  perform 1 from public.channel_source_state
  where id in ('darkbyte','repository') order by id for update;
  update public.github_source_settings set format = 'json', mapping = p_mapping
  where lower(repository) = lower(p_repository) and not built_in
    and (format, mapping) is distinct from ('json', p_mapping)
  returning repository into saved_repository;
  if not found then
    return exists(select from public.github_source_settings
      where lower(repository) = lower(p_repository) and not built_in);
  end if;
  -- Existing rows stay visible if the refresh cannot read the new mapping.
  -- Their parser marker ensures a reparse even if the Git blob did not change.
  update public.channel_source_catalog set event_meta = event_meta - 'source_parser_version'
  where source_id = 'darkbyte' and is_present and event_meta->>'source_repository' = saved_repository;
  update public.channel_source_state
  set lease_id = null, lease_until = null, last_checked_at = clock_timestamp()
  where id in ('darkbyte','repository');
  return true;
end
$$;
revoke all on function public.update_github_source_mapping(text,jsonb)
from public, anon, authenticated;
grant execute on function public.update_github_source_mapping(text,jsonb) to service_role;
notify pgrst, 'reload schema';
