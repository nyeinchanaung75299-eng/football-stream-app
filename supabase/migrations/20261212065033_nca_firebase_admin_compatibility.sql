-- Resolve the current verified identity to the original NCA profile.
create or replace function public.nca_authenticated_profile_id()
returns uuid
language sql
stable
set search_path = ''
as $function$
  with claims as (select auth.jwt() as jwt)
  select case
    when jwt ->> 'iss' like 'https://securetoken.google.com/%'
      then public.nca_admin_profile_id()
    when (jwt ->> 'sub') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
      then (jwt ->> 'sub')::uuid
    else null
  end
  from claims;
$function$;

revoke all on function public.nca_authenticated_profile_id() from public;
grant execute on function public.nca_authenticated_profile_id() to anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.check_source_match_admin_session()
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select case
    when auth.jwt() ->> 'iss' like 'https://securetoken.google.com/%' then
      case when public.nca_admin_profile_id() is null then 'forbidden' else 'admin' end
    when public.nca_authenticated_profile_id() is null or not exists (
      select 1
      from auth.sessions as session
      join auth.users as account on account.id = session.user_id
      where session.id = case
        when (auth.jwt() ->> 'session_id') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
          then (auth.jwt() ->> 'session_id')::uuid
      end
        and session.user_id = public.nca_authenticated_profile_id()
        and (session.not_after is null or session.not_after > now())
        and account.deleted_at is null
        and not coalesce(account.is_anonymous, false)
        and (account.banned_until is null or account.banned_until <= now())
    ) then 'invalid_session'
    when exists (
      select 1 from public.profiles as profile
      where profile.id = public.nca_authenticated_profile_id() and profile.role = 'admin'
    ) then 'admin'
    else 'forbidden'
  end;
$function$
;

CREATE OR REPLACE FUNCTION public.import_match_source_lines(p_match_id uuid, p_lines jsonb, p_source text, p_room jsonb, p_request_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare was_existing boolean; item jsonb; config jsonb; line public.stream_links%rowtype; existing public.source_import_requests%rowtype;
 room jsonb; logical text; fingerprint text; payload_hash text; saved uuid; ids jsonb:='[]'; changed boolean; result jsonb;
begin
 if public.nca_authenticated_profile_id() is null or not public.is_admin() then raise exception 'Admin access required' using errcode='42501'; end if;
 if p_request_id is null or jsonb_typeof(p_lines) is distinct from 'array' or jsonb_array_length(p_lines) not between 1 and 50
 or p_source is null or p_source not in ('soco','yyzb','cola','fawa','arena','roxie','crichd','playz') then raise exception 'Invalid source selection'; end if;
 room:=coalesce(p_room,'{}'::jsonb);
 if jsonb_typeof(room)<>'object' or octet_length(room::text)>8192 then raise exception 'Invalid source identity'; end if;
 -- Keep only resolver identity metadata, never supplied cookies/auth headers.
 select coalesce(jsonb_object_agg(key,value),'{}') into room from jsonb_each(room)
 where key in ('room_num','schedule_id','page_url','watch_url','source_id');
 payload_hash:=encode(sha256(convert_to(jsonb_build_array(p_match_id,p_source,room,p_lines)::text,'UTF8')),'hex');
 perform pg_advisory_xact_lock(hashtextextended(p_request_id::text,0));
 select * into existing from public.source_import_requests where id=p_request_id;
 if found then
  if existing.owner_id<>public.nca_authenticated_profile_id() or existing.payload_hash<>payload_hash then raise exception 'Import request changed; review selection again'; end if;
  return existing.response;
 end if;
 perform 1 from public.matches m where m.id=p_match_id and m.is_active and m.deleted_at is null for update;
 if not found then raise exception 'Match was removed or hidden. Choose an active match'; end if;
 for item in select value from jsonb_array_elements(p_lines) loop
  config:=jsonb_build_object('stream_url',btrim(coalesce(item->>'stream_url',item->>'url','')),
   'stream_type',coalesce(item->>'stream_type','auto'),'referer',nullif(btrim(item->>'referer'),''),
   'origin',nullif(btrim(item->>'origin'),''),'key_id',nullif(lower(replace(btrim(item->>'key_id'),'-','')),''),
   'key_data',nullif(lower(replace(btrim(item->>'key_data'),'-','')),''));
  if config->>'stream_url' !~ '^https?://[^[:space:]/@]+([/?#][^[:space:]]*)?$'
   or octet_length(config->>'stream_url')>8192
   or config->>'stream_type' not in ('auto','hls','dash','flv','mp4') then raise exception 'Invalid direct stream URL'; end if;
  for fingerprint in select value from jsonb_each_text(config) where key in ('referer','origin') and value is not null loop
   if fingerprint !~ '^https?://[^[:space:]/@]+([/?#][^[:space:]]*)?$' or length(fingerprint)>2048 then raise exception 'Invalid Referer or Origin'; end if;
  end loop;
  if (config->>'key_id' is null)<>(config->>'key_data' is null) or
   (config->>'key_id' is not null and (config->>'stream_type'<>'dash' or config->>'key_id' !~ '^[a-f0-9]{32}$' or config->>'key_data' !~ '^[a-f0-9]{32}$')) then
   raise exception 'DASH requires a complete valid key pair'; end if;
  fingerprint:=public.stream_configuration_hash(config);
  logical:=encode(sha256(convert_to(jsonb_build_array(room,coalesce(item->>'source_line_id',item->>'label','Stream'),
   config->>'stream_type',coalesce(item->>'resolution','Auto'),config->>'referer',config->>'origin',config->>'key_id')::text,'UTF8')),'hex');
  saved:=null;
  select l.* into line from public.imported_source_lines r join public.stream_links l on l.id=r.link_id
   where r.match_id=p_match_id and r.source=p_source and r.logical_key=logical for update of l;
  if found then saved:=line.id; end if;
  if saved is null then
   select l.* into line from public.stream_links l where l.match_id=p_match_id and l.channel_line_id is null and not coalesce(l.use_webview,false)
    and not exists(select from public.channel_source_match_links c where c.stream_link_id=l.id)
    and public.stream_configuration_hash(to_jsonb(l))=fingerprint order by l.created_at,l.id limit 1 for update;
   if found then saved:=line.id; end if;
  end if;
  -- Migrate a unique legacy provider line without guessing by URL alone.
  if saved is null and (select count(*) from public.stream_links l where l.match_id=p_match_id and l.channel_line_id is null and l.label=item->>'label'
   and l.stream_type=config->>'stream_type' and coalesce(l.referer,'')=coalesce(config->>'referer','') and coalesce(l.origin,'')=coalesce(config->>'origin','')
   and coalesce(l.key_id,'')=coalesce(config->>'key_id','') and coalesce(l.key_data,'')=coalesce(config->>'key_data','')
   and not coalesce(l.use_webview,false) and not exists(select from public.imported_source_lines r where r.link_id=l.id)
   and not exists(select from public.channel_source_match_links c where c.stream_link_id=l.id))=1 then
   select l.* into line from public.stream_links l where l.match_id=p_match_id and l.channel_line_id is null and l.label=item->>'label'
    and l.stream_type=config->>'stream_type' and coalesce(l.referer,'')=coalesce(config->>'referer','') and coalesce(l.origin,'')=coalesce(config->>'origin','')
    and coalesce(l.key_id,'')=coalesce(config->>'key_id','') and coalesce(l.key_data,'')=coalesce(config->>'key_data','')
    and not coalesce(l.use_webview,false) and not exists(select from public.imported_source_lines r where r.link_id=l.id)
    and not exists(select from public.channel_source_match_links c where c.stream_link_id=l.id) for update;
   saved:=line.id;
  end if;
  was_existing:=saved is not null;
  if saved is null then
   insert into public.stream_links(match_id,label,resolution,stream_type,stream_url,referer,origin,key_id,key_data,is_active,expires_at)
   values(p_match_id,left(coalesce(nullif(item->>'label',''),'Stream'),180),left(coalesce(item->>'resolution','Auto'),80),
    config->>'stream_type',config->>'stream_url',config->>'referer',config->>'origin',config->>'key_id',config->>'key_data',true,
    nullif(item->>'expires_at','')::timestamptz) returning id into saved;
  else
   changed:=public.stream_configuration_hash(to_jsonb(line))<>fingerprint;
   update public.stream_links l set stream_url=config->>'stream_url',stream_type=config->>'stream_type',referer=config->>'referer',
    origin=config->>'origin',key_id=config->>'key_id',key_data=config->>'key_data',is_active=true,
    expires_at=nullif(item->>'expires_at','')::timestamptz,
    health_status=case when changed then 'unknown' else l.health_status end,
    last_checked_at=case when changed then null else l.last_checked_at end
   where id=saved;
  end if;
  -- Exact duplicates retain existing provenance. A distinct configuration can
  -- never overwrite a working row just because its URL happens to be equal.
  insert into public.imported_source_lines(link_id,match_id,source,room,logical_key,config_hash,selector)
   values(saved,p_match_id,p_source,room,logical,fingerprint,jsonb_build_object('id',item->>'source_line_id','label',item->>'source_label','resolution',item->>'resolution','stream_type',item->>'stream_type'))
   on conflict(link_id) do update set last_resolved_at=now(),config_hash=excluded.config_hash;
  ids:=ids||jsonb_build_array(jsonb_build_object('id',saved,'label',item->>'label','already_present',was_existing));
 end loop;
 result:=jsonb_build_object('ok',true,'match_id',p_match_id,'lines',ids,'saved_count',jsonb_array_length(ids));
 insert into public.source_import_requests(id,owner_id,match_id,payload_hash,response) values(p_request_id,public.nca_authenticated_profile_id(),p_match_id,payload_hash,result);
 return result;
end $function$
;

CREATE OR REPLACE FUNCTION public.is_admin()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select exists (
    select 1
    from public.profiles
    where id = public.nca_authenticated_profile_id() and role = 'admin'
  );
$function$
;

CREATE OR REPLACE FUNCTION public.move_live_match_to_highlights(p_match_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare
  fixture public.matches;
begin
  if public.nca_authenticated_profile_id() is null or not public.is_admin() then
    raise exception 'Admin access required' using errcode = '42501';
  end if;
  select * into fixture from public.matches where id = p_match_id for update;
  if found then
    insert into public.highlight_matches (
      id, league, home_team, away_team, home_logo_url, away_logo_url,
      kickoff_at, home_score, away_score, is_finished
    ) values (
      fixture.id, fixture.league, fixture.home_team, fixture.away_team,
      fixture.home_logo_url, fixture.away_logo_url, fixture.kickoff_at,
      case when fixture.away_score is not null then fixture.home_score end,
      case when fixture.home_score is not null then fixture.away_score end,
      coalesce(fixture.is_finished, false)
    ) on conflict (id) do nothing;
  elsif not exists (select 1 from public.highlight_matches where id = p_match_id) then
    raise exception 'Match unavailable';
  end if;
  return public.permanently_delete_match(p_match_id);
end
$function$
;

CREATE OR REPLACE FUNCTION public.permanently_delete_match(p_match_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare saved uuid;
begin
 if public.nca_authenticated_profile_id() is null or not public.is_admin() then raise exception 'Admin access required' using errcode='42501'; end if;
 if p_match_id is null then raise exception 'Match id is required'; end if;
 perform 1 from public.matches where id=p_match_id for update;
 if not found then return jsonb_build_object('deleted',true,'already_deleted',true,'match_id',p_match_id); end if;
 delete from public.matches where id=p_match_id returning id into saved;
 if saved is null then raise exception 'Match could not be deleted; refresh and check access'; end if;
 return jsonb_build_object('deleted',true,'already_deleted',false,'match_id',saved);
end $function$
;

CREATE OR REPLACE FUNCTION public.publish_combat_match(p_event_id text, p_entries text[], p_kickoff_at timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  fixture public.channel_source_catalog;
  saved_id uuid;
  source_line record;
  home text;
  away text;
  kickoff timestamptz;
  line_count integer := 0;
begin
  if public.nca_authenticated_profile_id() is null or not public.is_admin() then
    raise exception 'Admin access required' using errcode = '42501';
  end if;
  if p_event_id is null or p_event_id !~ '^combat:[a-f0-9]{28}$'
     or coalesce(cardinality(p_entries), 0) not between 1 and 50 then
    return jsonb_build_object('ok', false, 'code', 'source_missing');
  end if;
  perform pg_advisory_xact_lock(hashtextextended(p_event_id, 0));
  select * into fixture from public.channel_source_catalog
  where source_id = 'darkbyte' and kind = 'event' and is_present
    and id = p_entries[1] for update;
  if not found or concat_ws(' ', fixture.name, fixture.event_meta->>'league',
       fixture.event_meta->>'source_category') !~* '(ufc|mma|boxing|mixed martial arts|one championship|one friday fights|one fight night)' then
    return jsonb_build_object('ok', false, 'code', 'source_missing');
  end if;
  home := nullif(btrim(fixture.event_meta->>'home_team'), '');
  away := nullif(btrim(fixture.event_meta->>'away_team'), '');
  if home is null or away is null then
    return jsonb_build_object('ok', false, 'code', 'metadata_pending');
  end if;
  kickoff := coalesce(nullif(fixture.event_meta->>'kickoff_at', '')::timestamptz, p_kickoff_at);
  if kickoff is null or kickoff < '2000-01-01' or kickoff >= '2100-01-01' then
    return jsonb_build_object('ok', false, 'code', 'kickoff_required');
  end if;
  select match_id into saved_id from public.combat_match_imports where event_id = p_event_id;
  if saved_id is null then
    insert into public.matches (
      league, home_team, away_team, home_logo_url, away_logo_url,
      kickoff_at, source, is_live, is_active, is_featured, publish_state, status_short
    ) values (
      coalesce(nullif(fixture.event_meta->>'league', ''), 'Combat Sports'), home, away,
      private.repository_import_logo(fixture.event_meta->>'home_logo_url'),
      private.repository_import_logo(fixture.event_meta->>'away_logo_url'),
      kickoff, 'combat', false, true, true, 'published', 'NS'
    ) returning id into saved_id;
    insert into public.combat_match_imports values (p_event_id, saved_id);
  elsif not exists (
    select 1 from public.matches where id = saved_id and is_active and not is_finished and deleted_at is null
  ) then
    return jsonb_build_object('ok', false, 'code', 'previously_finished');
  end if;

  for source_line in
    select c.id as entry_id, line->>'id' as line_id
    from public.channel_source_catalog c cross join lateral jsonb_array_elements(c.streams) line
    where c.source_id = 'darkbyte' and c.kind = 'event' and c.is_present
      and c.id = any(p_entries)
      and lower(btrim(c.event_meta->>'home_team')) = lower(home)
      and lower(btrim(c.event_meta->>'away_team')) = lower(away)
      and c.event_meta->>'kickoff_at' is not distinct from fixture.event_meta->>'kickoff_at'
      and line->>'id' is not null
      and line->>'stream_type' in ('hls', 'dash', 'mp4', 'flv')
      and line->>'stream_url' ~ '^https?://[^[:space:]]+$'
      and coalesce(line->>'configuration_status', '') <> 'requires_drm'
      and (
        (coalesce(line->>'key_id', '') = '' and coalesce(line->>'key_data', '') = '')
        or (line->>'key_id' ~* '^[a-f0-9]{32}$' and line->>'key_data' ~* '^[a-f0-9]{32}$')
      )
    order by c.id, line->>'id'
  loop
    perform public.add_connected_source_line_to_match(source_line.entry_id, source_line.line_id, saved_id);
    line_count := line_count + 1;
  end loop;
  return jsonb_build_object('ok', true, 'match_id', saved_id, 'line_count', line_count);
end
$function$
;

CREATE OR REPLACE FUNCTION public.save_channel_editor(p_channel_id uuid, p_fields jsonb, p_lines jsonb, p_removed_ids uuid[] DEFAULT '{}'::uuid[])
 RETURNS uuid
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare
  v_channel_id uuid := p_channel_id;
  item jsonb;
  previous public.channel_lines%rowtype;
  edited public.channel_lines%rowtype;
  line_id uuid;
  seen uuid[] := '{}'::uuid[];
  playback_changed boolean;
begin
  if public.nca_authenticated_profile_id() is null or not public.is_admin() then
    raise exception 'Admin access required' using errcode = '42501';
  end if;
  if jsonb_typeof(p_fields) is distinct from 'object'
    or jsonb_typeof(p_lines) is distinct from 'array'
    or jsonb_array_length(p_lines) not between 1 and 100 then
    raise exception 'Invalid channel edit';
  end if;
  if v_channel_id is null then
    insert into public.channels(name, category, image_url, sort_order, is_active, category_locked, image_locked)
    values (btrim(p_fields->>'name'), btrim(p_fields->>'category'), nullif(p_fields->>'image_url',''),
      coalesce((p_fields->>'sort_order')::integer,0), coalesce((p_fields->>'is_active')::boolean,false),
      true, coalesce((p_fields->>'image_locked')::boolean,false)) returning id into v_channel_id;
  else
    perform 1 from public.channels c where c.id = v_channel_id for update;
    if not found then raise exception 'Channel no longer exists or access was denied'; end if;
    update public.channels c set
      name = btrim(p_fields->>'name'), category = btrim(p_fields->>'category'),
      category_locked = true, image_url = nullif(p_fields->>'image_url',''),
      image_locked = case when p_fields ? 'image_locked' then (p_fields->>'image_locked')::boolean else c.image_locked end,
      sort_order = coalesce((p_fields->>'sort_order')::integer,0),
      is_active = coalesce((p_fields->>'is_active')::boolean,c.is_active)
    where c.id = v_channel_id;
  end if;
  for item in select value from jsonb_array_elements(p_lines) loop
    line_id := nullif(item->>'id','')::uuid;
    if line_id is not null then
      if line_id = any(seen) or line_id = any(p_removed_ids) then raise exception 'Duplicate channel line'; end if;
      select * into previous from public.channel_lines l where l.id = line_id and l.channel_id = v_channel_id for update;
      if not found then raise exception 'A channel line changed or was deleted. Reload before saving'; end if;
      seen := array_append(seen,line_id);
      -- An untouched line is represented by its ID only. Preserve every field.
      if item - 'id' = '{}'::jsonb then continue; end if;
      edited := jsonb_populate_record(previous, item - array['id','channel_id','is_active','health_status','last_checked_at','health_http_status','health_latency_ms']);
      playback_changed := row(previous.stream_url,previous.referer,previous.origin,previous.key_id,previous.key_data,previous.stream_type)
        is distinct from row(edited.stream_url,edited.referer,edited.origin,edited.key_id,edited.key_data,edited.stream_type);
      update public.channel_lines l set label=edited.label, stream_url=edited.stream_url,
        stream_type=edited.stream_type, referer=edited.referer, origin=edited.origin,
        key_id=edited.key_id,key_data=edited.key_data,sort_order=edited.sort_order,
        configuration_status=case when playback_changed then edited.configuration_status else l.configuration_status end,
        health_status=case when playback_changed then 'unknown' else l.health_status end,
        health_latency_ms=case when playback_changed then null else l.health_latency_ms end,
        health_http_status=case when playback_changed then null else l.health_http_status end,
        last_checked_at=case when playback_changed then null else l.last_checked_at end
      where l.id=line_id;
    else
      insert into public.channel_lines(channel_id,label,stream_url,stream_type,referer,origin,key_id,key_data,sort_order,configuration_status)
      values (v_channel_id,item->>'label',item->>'stream_url',coalesce(item->>'stream_type','auto'),nullif(item->>'referer',''),
        nullif(item->>'origin',''),nullif(item->>'key_id',''),nullif(item->>'key_data',''),coalesce((item->>'sort_order')::integer,0),
        coalesce(item->>'configuration_status','unverified'));
    end if;
  end loop;
  -- Only IDs explicitly removed by this edit may be deleted. Concurrently
  -- added lines and remotely deleted lines must never be recreated.
  delete from public.channel_lines l where l.channel_id=v_channel_id and l.id=any(p_removed_ids);
  return v_channel_id;
end;
$function$
;


alter policy "Admin report EPG discrepancies" on public.channel_epg_discrepancies
  with check ((select public.is_admin()) and created_by = (select public.nca_authenticated_profile_id()));
alter policy "Authenticated NCA admins may inspect verified TV guide assignme" on public.nca_epg_auto_match_channels
  using ((select public.is_admin()));
alter policy "read own or admin profiles" on public.profiles
  using (id = (select public.nca_authenticated_profile_id()) or (select public.is_admin()));

alter table public.channel_epg_discrepancies alter column created_by
  set default public.nca_authenticated_profile_id();
alter table public.stream_library alter column created_by
  set default public.nca_authenticated_profile_id();
