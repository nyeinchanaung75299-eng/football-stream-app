create table public.github_source_settings (
  repository text primary key check (repository ~ '^[A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9_.-]{1,100}$'),
  format text not null check (format in ('darkbyte','cfy','smiptv','allrounder','smsports','dudetv','nnn','json')),
  enabled boolean not null default true,
  mapping jsonb,
  check ((format='json')=(mapping is not null))
);
create unique index github_source_settings_name_idx on public.github_source_settings (lower(repository));
alter table public.github_source_settings enable row level security;
revoke all on public.github_source_settings from public,anon,authenticated;
grant select,insert on public.github_source_settings to service_role;
insert into public.github_source_settings(repository,format) values
 ('darkbyteprojects/iptv_png','darkbyte'),('Roshavarma/cfy','cfy'),
 ('nehalmahamuddev/SM-IPTV-Category-Playlists-Auto-Sync','smiptv'),
 ('dilzyking/allrounderlive','allrounder'),('sm-monirulislam/Upcoming-and-Live-Sports-Data','smsports'),
 ('mdjamsad9/dudetvapi','dudetv'),('sportlive18/NNN','nnn');

do $$
declare definition text;
begin
 definition:=pg_get_functiondef('public.commit_stream_hub_snapshot(uuid,text,jsonb,jsonb)'::regprocedure);
 if strpos(definition,'jsonb_array_length(p_unavailable_repositories)>8')=0 then raise exception 'Missing Hub limit'; end if;
 execute replace(definition,'jsonb_array_length(p_unavailable_repositories)>8','jsonb_array_length(p_unavailable_repositories)>20');
end $$;

create function public.set_github_source_enabled(p_repository text,p_enabled boolean)
returns boolean language plpgsql security invoker set search_path='' as $$
declare changed boolean;
begin
 -- Invalidate any jobs reading the prior settings before hiding catalog rows.
 perform 1 from public.channel_source_state where id in ('darkbyte','repository') order by id for update;
 update public.github_source_settings set enabled=p_enabled
 where repository=p_repository and enabled is distinct from p_enabled;
 changed:=found;
 if not changed then return exists(select from public.github_source_settings where repository=p_repository); end if;
 update public.channel_source_state set lease_id=null,lease_until=null,last_checked_at=clock_timestamp()
 where id in ('darkbyte','repository');
 if not p_enabled then
  -- Mixed-origin fixtures are rebuilt from the saved enabled Hub entries.
  update public.channel_source_catalog set is_present=false
  where is_present and (source_id='darkbyte' and event_meta->>'source_repository'=p_repository
    or source_id='repository' and event_meta->'repositories' ? p_repository);
 end if;
 return true;
end $$;
grant update on public.github_source_settings to service_role;
revoke all on function public.set_github_source_enabled(text,boolean) from public,anon,authenticated;
grant execute on function public.set_github_source_enabled(text,boolean) to service_role;
notify pgrst,'reload schema';

create function public.add_github_source(p_repository text,p_format text,p_mapping jsonb)
returns boolean language plpgsql security invoker set search_path='' as $$
begin
 perform pg_advisory_xact_lock(61203, 1);
 if (select count(*) from public.github_source_settings)>=20 then return false; end if;
 insert into public.github_source_settings(repository,format,mapping)
 values(p_repository,p_format,p_mapping) on conflict do nothing;
 return found;
end $$;
revoke all on function public.add_github_source(text,text,jsonb) from public,anon,authenticated;
grant execute on function public.add_github_source(text,text,jsonb) to service_role;

create function public.get_github_source_settings()
returns table(repository text,format text,enabled boolean,entries bigint,last_changed_at timestamptz)
language sql stable security invoker set search_path='' as $$
 select s.repository,s.format,s.enabled,count(c.id),max(c.updated_at)
 from public.github_source_settings s
 left join public.channel_source_catalog c on c.source_id='darkbyte' and c.is_present
  and c.event_meta->>'source_repository'=s.repository
 group by s.repository,s.format,s.enabled order by lower(s.repository)
$$;
revoke all on function public.get_github_source_settings() from public,anon,authenticated;
grant execute on function public.get_github_source_settings() to service_role;
