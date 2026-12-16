alter table nca_private.viewer_installations
  add column app_version text check (
    app_version is null or app_version ~ '^[0-9][0-9A-Za-z.+-]{0,31}$'
  );

create function public.note_viewer_activity(p_installation_id uuid, p_app_version text)
returns void language plpgsql security definer set search_path = ''
as $$
begin
  perform public.note_viewer_installation(p_installation_id);
  if p_app_version ~ '^[0-9][0-9A-Za-z.+-]{0,31}$' then
    update nca_private.viewer_installations
    set app_version = p_app_version, last_seen = now()
    where id = p_installation_id and app_version is distinct from p_app_version;
  end if;
end;
$$;

revoke all on function public.note_viewer_activity(uuid, text) from public;
grant execute on function public.note_viewer_activity(uuid, text) to anon, authenticated;

create function public.viewer_activity_report()
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
declare
  report jsonb;
begin
  if not public.is_admin() then
    raise exception 'Admin access required' using errcode = '42501';
  end if;

  with recent as (
    select last_seen, app_version from nca_private.viewer_installations
    where last_seen > now() - interval '30 days'
  ), versions as (
    select app_version as version, count(*) as count
    from recent
    group by app_version
  )
  select jsonb_build_object(
    'day', count(*) filter (where last_seen >= date_trunc('day', now(), 'Asia/Yangon')),
    'week', count(*) filter (where last_seen > now() - interval '7 days'),
    'month', count(*),
    'last_seen_at', (select max(last_seen) from nca_private.viewer_installations),
    'versions', coalesce((
      select jsonb_agg(to_jsonb(versions) order by count desc, version nulls last) from versions
    ), '[]'::jsonb)
  ) into report from recent;
  return report;
end;
$$;

revoke all on function public.viewer_activity_report() from public, anon;
grant execute on function public.viewer_activity_report() to authenticated;
