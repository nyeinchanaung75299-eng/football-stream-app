-- Keep historical import origins valid when adding the seventh active source.
alter table public.channel_repository_imports drop constraint channel_repository_imports_repository_check;
alter table public.channel_repository_imports add constraint channel_repository_imports_repository_check check(repository in (
 'rohmanabdu/lian','rohmanabdu/deqiaa','darkbyteprojects/iptv_png','Roshavarma/cfy',
 'nehalmahamuddev/SM-IPTV-Category-Playlists-Auto-Sync','dilzyking/allrounderlive',
 'sm-monirulislam/Upcoming-and-Live-Sports-Data','mdjamsad9/dudetvapi','sportlive18/NNN'));

do $$
declare signature regprocedure; definition text;
begin
 foreach signature in array array['public.import_repository_mpds(jsonb)'::regprocedure,
  'public.refresh_available_repository_channel_imports(jsonb,jsonb)'::regprocedure] loop
  definition:=pg_get_functiondef(signature);
  if strpos(definition,'''mdjamsad9/dudetvapi''')=0 then raise exception 'Repository allowlist missing'; end if;
  execute replace(replace(definition,'''mdjamsad9/dudetvapi''','''mdjamsad9/dudetvapi'',''sportlive18/NNN'''),
    'jsonb_array_length(p_unavailable_repositories)>8','jsonb_array_length(p_unavailable_repositories)>9');
 end loop;
end $$;

create index channel_source_viewer_combat_idx on public.channel_source_catalog
 ((event_meta #>> '{viewer_combat,id}')) where source_id='darkbyte' and is_present and event_meta ? 'viewer_combat';

-- The current APK accepts hexadecimal match IDs. Keep catalog IDs distinct
-- from Admin UUIDs, and let an operator's import control its own visibility.
create function private.viewer_combat_catalog(p_id text)
returns jsonb language plpgsql stable security invoker set search_path='' as $$
declare result jsonb;
begin
 if p_id is not null and p_id !~ '^[a-f0-9]{28}$' then raise exception 'Invalid combat id'; end if;

 with candidates as materialized (
  select c.*, c.event_meta #>> '{viewer_combat,id}' as event_id,
   nullif(c.event_meta->>'kickoff_at','')::timestamptz as kickoff,
   nullif(c.event_meta->>'end_at','')::timestamptz as event_end
  from public.channel_source_catalog c
  where c.source_id='darkbyte' and c.kind='event' and c.is_present and c.event_meta ? 'viewer_combat'
   and (p_id is null or c.event_meta #>> '{viewer_combat,id}'='combat:'||p_id)
   and not exists(select from public.combat_match_imports i where i.event_id=c.event_meta #>> '{viewer_combat,id}')
 ), eligible as materialized (
  select * from candidates
  where (kickoff > now()-interval '6 hours' or (kickoff is null and
   event_meta->>'source_civil_date' ~ '^\d{4}-\d{2}-\d{2}$' and
   event_meta->>'source_civil_date' >= to_char(now() at time zone 'UTC','YYYY-MM-DD'))) and (event_end is null or event_end<=kickoff or event_end>now())
   and lower(coalesce(event_meta->>'source_status','')) not in ('ft','finished','ended','completed','cancelled','canceled','abandoned')
 ), fixtures as (
  select distinct on (event_id) * from eligible order by event_id,
   (nullif(event_meta->>'home_team','') is null),id
 ), lines as (
  select distinct on (e.event_id,line->>'stream_url',line->>'referer',line->>'origin')
   e.event_id,line from eligible e cross join lateral jsonb_array_elements(e.streams) line
  where line->>'stream_type' in ('hls','mp4','dash','flv') and line->>'stream_url' like 'https://%'
   and coalesce(line->>'configuration_status','')<>'requires_drm'
   and coalesce(line->>'key_id','')='' and coalesce(line->>'key_data','')=''
   and coalesce(line->>'license_url','')='' and coalesce(line->>'drm_type','none') in ('','none')
  order by e.event_id,line->>'stream_url',line->>'referer',line->>'origin',e.id,line->>'id'
 )
 select case when p_id is null then jsonb_build_object('matches',coalesce((
  select jsonb_agg(jsonb_build_object('id',substr(f.event_id,8),'source','combat',
   'league',f.event_meta #>> '{viewer_combat,category}',
   'home_team',coalesce(nullif(f.event_meta->>'home_team',''),f.event_meta #>> '{viewer_combat,name}'),
   'away_team',coalesce(nullif(f.event_meta->>'away_team',''),f.event_meta #>> '{viewer_combat,category}'),
   'home_logo_url',f.event_meta->>'home_logo_url','away_logo_url',f.event_meta->>'away_logo_url',
   'kickoff_at',f.kickoff,'source_civil_date',f.event_meta->>'source_civil_date',
   'event_title',case when nullif(f.event_meta->>'home_team','') is null or nullif(f.event_meta->>'away_team','') is null
     or lower(f.event_meta->>'home_team')=lower(f.event_meta->>'away_team') then f.event_meta #>> '{viewer_combat,name}' end,'is_featured',true,'publish_state','published','is_finished',false,
   'is_live',f.kickoff<=now() and (coalesce(f.event_end>now(),false) or lower(f.event_meta->>'source_status')='live'),
   'stream_count',(select count(*) from lines l where l.event_id=f.event_id)) order by f.kickoff,f.id)
  from fixtures f),'[]'::jsonb))
 else jsonb_build_object('match_valid',exists(select from fixtures),'streams',coalesce((
  select jsonb_agg(jsonb_build_object('id',line->>'id','label',line->>'label','stream_url',line->>'stream_url',
   'referer',line->>'referer','origin',line->>'origin','stream_type',line->>'stream_type',
   'is_active',true,'use_webview',false,'health_status','unknown') order by line->>'id') from lines),'[]'::jsonb)) end into result;
 return result;
end $$;
revoke all on function private.viewer_combat_catalog(text) from public,anon,authenticated;

-- No arguments: app and mirror callers can only request safe listing metadata.
create function public.get_viewer_combat_schedule() returns setof jsonb
 language sql stable security definer set search_path='' as $$
 select value from jsonb_array_elements(private.viewer_combat_catalog(null)->'matches')
$$;
revoke all on function public.get_viewer_combat_schedule() from public;
grant execute on function public.get_viewer_combat_schedule() to anon,authenticated,service_role;

create function public.get_viewer_combat_for_gateway(p_id text,p_secret text)
returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
 if not exists(select from private.gateway_secrets s where s.name='cloudflare_playback'
  and s.secret_hash=encode(extensions.digest(coalesce(p_secret,''),'sha256'),'hex')) then
  raise exception 'unauthorized gateway' using errcode='42501';
 end if;
 return private.viewer_combat_catalog(p_id);
end $$;
revoke all on function public.get_viewer_combat_for_gateway(text,text) from public;
grant execute on function public.get_viewer_combat_for_gateway(text,text) to anon,authenticated,service_role;
notify pgrst,'reload schema';
