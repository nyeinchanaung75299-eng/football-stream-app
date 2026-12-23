-- Channel audit 2026-12-23 (server-side, no APK): EPG bindings that never
-- published (IC_CA/IC_UY/IC_DE/MX Fox IDs absent from their feeds), new
-- exact-variant bindings with fresh programmes, broken/wrong/missing
-- logos (image_locked so source sync keeps them), and wrong channel
-- names (name_locked so an owned-channel source refresh keeps them;
-- Admin edits still work). Every update is guarded on the audited
-- current value, so a channel changed since the audit is left alone.
alter table public.channels add column if not exists name_locked boolean not null default false;
comment on column public.channels.name_locked is
 'Keep the operator-verified channel name during connected-source metadata refreshes';

CREATE OR REPLACE FUNCTION public.link_channel_source_entry(p_entry_id text, p_target_channel_id uuid DEFAULT NULL::uuid, p_refresh_only boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare e public.channel_source_catalog; l public.channel_source_links;
 config jsonb; old_config jsonb; m jsonb; old_item record; line_id uuid;
 changed integer:=0; position integer; was_enabled boolean; rows_changed integer; shared_line boolean;
begin
 -- Lock the catalog entry first in both refresh/import paths, so concurrent
 -- imports cannot duplicate channels or deadlock against a source refresh.
 select * into e from public.channel_source_catalog where id=p_entry_id for update;
 if not found then raise exception 'Source entry not found'; end if;
 select * into l from public.channel_source_links where entry_id=p_entry_id for update;
 if not found then
  if p_refresh_only then return jsonb_build_object('updated_lines',0); end if;
  if not e.is_present or e.stream_count=0 then raise exception 'No native stream in source entry'; end if;

  if p_target_channel_id is null and jsonb_array_length(e.streams)=1 then
   select cl.channel_id into p_target_channel_id from public.channel_lines cl
   join public.channels channel on channel.id=cl.channel_id
   where public.same_channel_mpd_configuration(cl.id,e.streams->0) or row(cl.stream_url,coalesce(cl.referer,''),coalesce(cl.origin,''),coalesce(cl.key_id,''),coalesce(cl.key_data,''))
    is not distinct from row(e.streams->0->>'stream_url',coalesce(e.streams->0->>'referer',''),coalesce(e.streams->0->>'origin',''),
     coalesce(e.streams->0->>'key_id',''),coalesce(e.streams->0->>'key_data',''))
    and (cl.stream_type=e.streams->0->>'stream_type' or cl.stream_type='auto' or e.streams->0->>'stream_type'='auto')
   order by channel.is_active desc,(channel.epg_id is not null and channel.epg_source is not null) desc,cl.created_at,cl.id limit 1;
  end if;
  if p_target_channel_id is null then

   insert into public.channels(name,category,image_url)
    values(e.name,e.category,e.image_url) returning id into p_target_channel_id;
   insert into public.channel_source_links(entry_id,channel_id,owns_channel)
    values(e.id,p_target_channel_id,true) returning * into l;
  else
   if not exists(select from public.channels where id=p_target_channel_id) then raise exception 'Channel not found'; end if;
   insert into public.channel_source_links(entry_id,channel_id,owns_channel)
    values(e.id,p_target_channel_id,false) returning * into l;
  end if;
 end if;
 if not l.follow_updates then return jsonb_build_object('channel_id',l.channel_id,'updated_lines',0); end if;
 if not e.is_present or e.stream_count=0 then
  -- A removed/broken upstream record must not delete the operator's saved
  -- channel. Keep the last good configuration and show its missing status.
  update public.channel_source_links set source_missing=true where entry_id=e.id;
  return jsonb_build_object('channel_id',l.channel_id,'updated_lines',0);
 end if;
 if l.owns_channel then
  update public.channels set name=case when name_locked then name else e.name end,category=e.category,
    image_url=case when image_locked then image_url else e.image_url end
   where id=l.channel_id and (name,category,image_url) is distinct from
    (case when name_locked then name else e.name end,e.category,case when image_locked then image_url else e.image_url end);
 end if;
 m:=l.line_map;
 for config in select value from jsonb_array_elements(e.streams) loop
  -- Deleting an imported line is an explicit operator rejection. Its source
  -- entry/line ID must not be resurrected by a later catalog sync. Other
  -- entries and sibling lines continue refreshing normally.
  if exists (
    select 1 from public.channel_source_line_suppressions suppressed
    where suppressed.entry_id=e.id
      and suppressed.channel_id=l.channel_id
      and suppressed.source_line_id=config->>'id'
  ) then
    m:=m-(config->>'id');
    continue;
  end if;
  old_config:=m->(config->>'id');line_id:=nullif(old_config->>'line_id','')::uuid;
  if line_id is not null and not exists(select from public.channel_lines where id=line_id and channel_id=l.channel_id) then line_id:=null; end if;
  shared_line:=coalesce((old_config->>'shared')::boolean,false);
  if shared_line and line_id is not null and exists(
   select from public.channel_lines where id=line_id and
    (label,stream_url,stream_type,referer,origin,key_id,key_data) is distinct from
    (config->>'label',config->>'stream_url',config->>'stream_type',config->>'referer',config->>'origin',config->>'key_id',config->>'key_data')) then
   line_id:=null;shared_line:=false;
  end if;
  if line_id is null then
   select id into line_id from public.channel_lines
    where public.same_channel_mpd_configuration(id,config) or (channel_id=l.channel_id and
     (stream_url,referer,origin,key_id,key_data) is not distinct from
     (config->>'stream_url',config->>'referer',config->>'origin',config->>'key_id',config->>'key_data')
     and (stream_type=config->>'stream_type' or stream_type='auto' or config->>'stream_type'='auto'))
    order by sort_order,created_at limit 1;
   shared_line:=line_id is not null;
   if line_id is null then
   select coalesce(max(sort_order),-1)+1 into position from public.channel_lines where channel_id=l.channel_id;
   insert into public.channel_lines(channel_id,label,stream_url,stream_type,referer,origin,key_id,key_data,sort_order)
    values(l.channel_id,config->>'label',config->>'stream_url',config->>'stream_type',
     config->>'referer',config->>'origin',config->>'key_id',config->>'key_data',position) returning id into line_id;
   changed:=changed+1;shared_line:=false;
   end if;
  else
   update public.channel_lines set label=config->>'label',stream_url=config->>'stream_url',stream_type=config->>'stream_type',
    referer=config->>'referer',origin=config->>'origin',key_id=config->>'key_id',key_data=config->>'key_data',
    health_status='unknown',last_checked_at=null,health_latency_ms=null,health_http_status=null
    where id=line_id and (label,stream_url,stream_type,referer,origin,key_id,key_data) is distinct from
     (config->>'label',config->>'stream_url',config->>'stream_type',config->>'referer',config->>'origin',config->>'key_id',config->>'key_data');
   get diagnostics rows_changed=row_count;changed:=changed+rows_changed;
   if coalesce((old_config->>'source_missing')::boolean,false) then
    update public.channel_lines set is_active=coalesce((old_config->>'was_enabled')::boolean,true) where id=line_id;
   end if;
  end if;
  m:=jsonb_set(m,array[config->>'id'],jsonb_build_object('line_id',line_id,'source_missing',false,'shared',shared_line));
 end loop;
 for old_item in select key,value from jsonb_each(m) loop
  if not exists(select from jsonb_array_elements(e.streams) item where item->>'id'=old_item.key)
    and not coalesce((old_item.value->>'source_missing')::boolean,false) then
   if coalesce((old_item.value->>'shared')::boolean,false) then
    m:=m-old_item.key;continue;
   end if;
   line_id:=(old_item.value->>'line_id')::uuid;
   select is_active into was_enabled from public.channel_lines where id=line_id and channel_id=l.channel_id;
   update public.channel_lines set is_active=false where id=line_id and channel_id=l.channel_id;
   m:=jsonb_set(m,array[old_item.key],old_item.value||jsonb_build_object('source_missing',true,'was_enabled',coalesce(was_enabled,false)));
  end if;
 end loop;
 update public.channel_source_links set line_map=m,source_missing=false,last_synced_at=now() where entry_id=e.id;
 return jsonb_build_object('channel_id',l.channel_id,'updated_lines',changed);
end $function$;


update public.channels set epg_source='GH:talk_mx',epg_id='I338.61704.schedulesdirect.org' where id='a27c2276-92ad-5bf8-9340-7c6bd74069c6' and epg_source='MX1' and epg_id='FOX.SPORTS.mx';
update public.channels set epg_source='GH:talk_mx',epg_id='I341.71328.schedulesdirect.org' where id='325ae2d4-26e9-5be0-9fed-d289d014528c' and epg_source='MX1' and epg_id='FOX.SPORTS.2.mx';
update public.channels set epg_source='GH:talk_mx',epg_id='I343.112239.schedulesdirect.org' where id='d7546546-cd30-54b0-9e13-24f3ed612e3e' and epg_source='MX1' and epg_id='FOX.SPORTS.3.mx';
update public.channels set epg_source='GH:talk_mx',epg_id='I338.61704.schedulesdirect.org' where id='1b664ea0-17d7-53cd-af9f-8a47aa4bdd76' and epg_source='MX1' and epg_id='FOX.SPORTS.mx';
update public.channels set epg_source='GH:talk_mx',epg_id='I341.71328.schedulesdirect.org' where id='65f1ffb5-1115-5f92-8da7-0a35e354a4b3' and epg_source='MX1' and epg_id='FOX.SPORTS.2.mx';
update public.channels set epg_source='GH:talk_mx',epg_id='I343.112239.schedulesdirect.org' where id='108bf704-bfb6-5179-8a9c-04248f9d78db' and epg_source='MX1' and epg_id='FOX.SPORTS.3.mx';
update public.channels set epg_source='UY1',epg_id='UNIVERSAL.CINEMA.HD.uy' where id='0031fe94-6088-57b5-858c-54b0d09cc630' and epg_source='IC_UY' and epg_id='UNIVERSALCINEMA.uy';
update public.channels set epg_source='UY1',epg_id='UNIVERSAL.COMEDY.HD.uy' where id='5e5e1587-d466-5563-96bc-18d55dbf9c15' and epg_source='IC_UY' and epg_id='UNIVERSALCOMEDY.uy';
update public.channels set epg_source='UY1',epg_id='UNIVERSAL.CRIME.HD.uy' where id='364b3225-fd49-5ad9-97d1-9b8cc047c44c' and epg_source='IC_UY' and epg_id='UNIVERSALCRIME.uy';
update public.channels set epg_source='UY1',epg_id='UNIVERSAL.REALITY.HD.uy' where id='946dd570-e59f-5a63-bb17-6dd2e5616e1f' and epg_source='IC_UY' and epg_id='UNIVERSALREALITY.uy';
update public.channels set epg_source='UY1',epg_id='UNIVERSAL.PREMIERE.HD.uy' where id='e6b00b11-49bf-501f-aa7e-df48d316feca' and epg_source='IC_UY' and epg_id='UNIVERSALPREMIERE.uy';
update public.channels set epg_source='DE1',epg_id='sportdigital.Fussball.de' where id='f5eb0f5f-7c91-5c6b-bbf6-6fad280b0f4d' and epg_source='IC_DE' and epg_id='SPORTDIGITALFUSSBALL.de';
update public.channels set epg_source='CA2',epg_id='TSN.3.ca2' where id='dddab42c-265d-4253-995f-401b221a35b5' and epg_source='IC_CA' and epg_id='TSN3.ca';
update public.channels set epg_source='CA2',epg_id='TSN.1.ca2' where id='4f349589-7e3d-53e3-a347-9145583f41d0' and epg_source='IC_CA' and epg_id='TSN1.ca';
update public.channels set epg_source='CA2',epg_id='TSN.2.ca2' where id='f56808db-6ac6-53da-a0ce-8132645d3a69' and epg_source='IC_CA' and epg_id='TSN2.ca';
update public.channels set epg_source='CA2',epg_id='TSN.3.ca2' where id='6b4fcd29-1baf-5157-b42d-6c89c3ad6e7e' and epg_source='IC_CA' and epg_id='TSN3.ca';
update public.channels set epg_source='CA2',epg_id='TSN.4.ca2' where id='e75658f5-b48a-5a13-b933-bb83871bd98e' and epg_source='IC_CA' and epg_id='TSN4.ca';
update public.channels set epg_source='CA2',epg_id='TSN.5.ca2' where id='30a8e1af-30c1-5333-a593-fe41b8c1d101' and epg_source='IC_CA' and epg_id='TSN5.ca';
update public.channels set epg_source='UK1',epg_id='Premier.Sports.2.HD.uk' where id='7a6a8818-7a15-45a2-a786-e010afb978d1' and epg_id is null and epg_source is null;
update public.channels set epg_source='UK1',epg_id='Premier.Sports.2.HD.uk' where id='9e414941-a103-4724-a6ff-1abd8903d8a1' and epg_id is null and epg_source is null;
update public.channels set epg_source='UK1',epg_id='TNT.Sports.3.HD.uk' where id='4a225cf4-e42d-45f3-a0c7-d2a2f3f28496' and epg_id is null and epg_source is null;
update public.channels set epg_source='UK1',epg_id='TNT.Sports.4.HD.uk' where id='7d12bd9d-dd49-464a-b39f-4e9464bceee6' and epg_id is null and epg_source is null;
update public.channels set epg_source='CA2',epg_id='TSN.5.ca2' where id='d23ffd74-7864-4af0-bc9e-3fc8b951a3ee' and epg_id is null and epg_source is null;
update public.channels set epg_source='IT1',epg_id='Inter.TV.it' where id='aebbebe2-846f-4c67-b98d-cb31d3d70b5d' and epg_id is null and epg_source is null;
update public.channels set epg_source='IT1',epg_id='Italia.1.it' where id='01f2c8e1-f613-4ea0-9fe4-4cd1e3434f9b' and epg_id is null and epg_source is null;
update public.channels set epg_source='ES1',epg_id='Real.Madrid.TV.es' where id='593d96aa-842d-4dc9-aca3-d386e796c94a' and epg_id is null and epg_source is null;
update public.channels set epg_source='ES1',epg_id='La.1.es' where id='0681fa79-1c44-4002-888e-e53006a725a9' and epg_id is null and epg_source is null;
update public.channels set epg_source='DE1',epg_id='Sky.Sport.F1.de' where id='bcf31e24-ba07-4615-9414-6d1cbc267689' and epg_id is null and epg_source is null;
update public.channels set epg_source='DE1',epg_id='Sky.Sport.F1.de' where id='002e76a8-5c1c-466d-8c2c-903ec59edc28' and epg_id is null and epg_source is null;
update public.channels set epg_source='DE1',epg_id='Sky.Sport.Tennis.de' where id='6ea7d7f0-943b-40ec-882a-2d2e00644796' and epg_id is null and epg_source is null;
update public.channels set epg_source='DE1',epg_id='Sky.Sport.Top.Event.de' where id='5a18b207-2b55-43f5-a154-d87aba1d6e1f' and epg_id is null and epg_source is null;
update public.channels set epg_source='DE1',epg_id='Sky.Sport.Bundesliga.de' where id='13e6bcab-948f-40c5-8799-bb4b66f5e4ae' and epg_id is null and epg_source is null;
update public.channels set epg_source='DE1',epg_id='Sky.Sport.Bundesliga.de' where id='50a47373-be36-4de3-9d46-7c4f240d6b36' and epg_id is null and epg_source is null;
update public.channels set epg_source='GH:talk_uk',epg_id='I1081.87578.schedulesdirect.org' where id='0b5f5343-0168-484e-b2f0-aa156421abf3' and epg_id is null and epg_source is null;
update public.channels set epg_source='GH:talk_uk',epg_id='I1002.67695.schedulesdirect.org' where id='cf9e5a3f-ba51-4fbf-a9ea-2674b8f8f521' and epg_id is null and epg_source is null;
update public.channels set epg_source='GH:talk_uk',epg_id='I1099.116645.schedulesdirect.org' where id='7416d9df-2897-4e8f-a1b0-08ef774000c1' and epg_id is null and epg_source is null;
update public.channels set epg_source='GH:talk_uk',epg_id='I1099.116645.schedulesdirect.org' where id='660a90e8-0e9c-4a42-82bb-c5249a643685' and epg_id is null and epg_source is null;
update public.channels set epg_source='US2',epg_id='NBA.TV.HD.us2' where id='77eae660-5f8e-42cc-888c-b3337e02c77b' and epg_id is null and epg_source is null;
update public.channels set epg_source='IN4',epg_id='DD.Sports.in' where id='ec1b08e5-9644-5814-8941-dedc65d589f7' and epg_id is null and epg_source is null;
update public.channels set epg_source='US2',epg_id='beIN.Sports.USA.HD.us2' where id='2e51b907-aabb-49a8-9316-b91814717501' and epg_id is null and epg_source is null;
update public.channels set epg_source='US2',epg_id='NFL.RedZone.HD.us2' where id='9a0e792a-a558-51b8-8e41-b3ae509825b9' and epg_id is null and epg_source is null;
update public.channels set epg_source='GH:talk_freetv',epg_id='199683.Plex' where id='5c0f2bea-acad-521c-8b62-0c2c7e80513b' and epg_id is null and epg_source is null;
update public.channels set epg_source='GH:talk_freetv',epg_id='134814.Plex' where id='7097b8dc-dccd-585b-b6ad-8a373131e61b' and epg_id is null and epg_source is null;
update public.channels set epg_source='GH:talk_freetv',epg_id='123433.Plex' where id='be7c89a4-4126-5802-9173-91621e410e7b' and epg_id is null and epg_source is null;
update public.channels set epg_source='GH:talk_freetv',epg_id='126439.Plex' where id='91be8a1c-4277-5f60-ad5f-79b864bd37eb' and epg_id is null and epg_source is null;
update public.channels set epg_source='GH:talk_freetv',epg_id='132922.SamsungTVPlus' where id='9f9c0785-4e9c-5b84-b4c8-521b18a526b0' and epg_id is null and epg_source is null;
update public.channels set epg_source='GH:talk_freetv',epg_id='134889.Plex' where id='e377d619-d332-5ddd-a70b-a1224344df70' and epg_id is null and epg_source is null;
update public.channels set epg_source='GH:talk_freetv',epg_id='152131.Plex' where id='6ab8f81c-a90e-56b8-bb73-50a6ff21767a' and epg_id is null and epg_source is null;
update public.channels set epg_source='GH:talk_freetv',epg_id='164769.SamsungTVPlus' where id='a13e6098-37a3-479a-9d3e-2e769daf63bd' and epg_id is null and epg_source is null;
update public.channels set epg_source='GH:talk_freetv',epg_id='146962.Plex' where id='ba43b2bb-82e3-422c-ab0c-6ec3b133a9df' and epg_id is null and epg_source is null;
update public.channels set epg_source='GH:talk_freetv',epg_id='146769.Plex' where id='f9b30ef6-ffde-5bc8-86d5-2036acbd7fc3' and epg_id is null and epg_source is null;
update public.channels set epg_source='GH:talk_sports',epg_id='UFC.sports' where id='124da52a-ee80-4867-8f5d-e8a8064ae54c' and epg_id is null and epg_source is null;
update public.channels set epg_source='GH:talk_sports',epg_id='UFC.sports' where id='67285009-c758-4615-9a98-4ba53c4822f1' and epg_id is null and epg_source is null;
update public.channels set epg_source='US2',epg_id='FS1.HD.us2' where id='6f15c9dc-a245-4083-b968-77d3984c8bc4' and epg_id is null and epg_source is null;
update public.channels set epg_source='US2',epg_id='FS1.HD.us2' where id='825a16a0-06cb-4169-b932-1a4452bb0a19' and epg_id is null and epg_source is null;
update public.channels set epg_source='US2',epg_id='FS1.HD.us2' where id='f2a10b30-da08-49b1-85ec-7b417d1d6dac' and epg_id is null and epg_source is null;
update public.channels set epg_source='US2',epg_id='FS1.HD.us2' where id='fd334a22-8f6a-4992-acf3-11995109784b' and epg_id is null and epg_source is null;
update public.channels set epg_source='GH:talk_mx',epg_id='I338.61704.schedulesdirect.org' where id='2c774520-dbcb-4370-8939-0ff7211bb333' and epg_id is null and epg_source is null;
update public.channels set epg_source='GH:talk_mx',epg_id='I338.61704.schedulesdirect.org' where id='26ab0b0f-50d0-59fb-90bf-36482ce5a2f1' and epg_id is null and epg_source is null;
update public.channels set epg_source='GH:talk_mx',epg_id='I343.112239.schedulesdirect.org' where id='541f86f7-aab5-481c-9f51-6064d42967e6' and epg_id is null and epg_source is null;
update public.channels set epg_source='GH:talk_mx',epg_id='I343.112239.schedulesdirect.org' where id='3271e4f3-ea7f-4fd2-886b-be66ccb94dc2' and epg_id is null and epg_source is null;
update public.channels set epg_source='DE1',epg_id='Sky.Sport.Mix.de' where id='f5679ef8-014d-42b7-960d-fba59a065cb8' and epg_id is null and epg_source is null;
update public.channels set epg_source='DE1',epg_id='Sky.Sport.Top.Event.de' where id='7108847e-a69c-4676-91bb-14dff53ebcb3' and epg_id is null and epg_source is null;
update public.channels set epg_source='DE1',epg_id='Sky.Sport.Top.Event.de' where id='17ade41c-6b94-4ae0-bd9b-453675361b35' and epg_id is null and epg_source is null;
update public.channels set epg_source='DE1',epg_id='Sky.Sport.Top.Event.de' where id='57f0367b-54f2-4f8b-8615-9c9ad72e5d5b' and epg_id is null and epg_source is null;
update public.channels set epg_source='DE1',epg_id='Sky.Sport.Top.Event.de' where id='d19c731d-ee77-48cc-9bd1-4f45bc765d78' and epg_id is null and epg_source is null;
update public.channels set epg_source='DE1',epg_id='Sky.Sport.F1.de' where id='ccec13e1-f790-4874-9d92-8b451acb9b3a' and epg_id is null and epg_source is null;
update public.channels set epg_source='GH:talk_freetv',epg_id='164769.SamsungTVPlus' where id='88ccd4ce-e6ef-4182-8681-8f1761a1ce9b' and epg_id is null and epg_source is null;
update public.channels set epg_source='GH:talk_freetv',epg_id='113991.Plex' where id='1a204e21-a42c-459e-8559-d1af114ba6d1' and epg_id is null and epg_source is null;
update public.channels set epg_source='GH:talk_sports',epg_id='UFC.sports' where id='8f9c9c85-3e4e-5d5d-9de8-920b47864ed8' and epg_id is null and epg_source is null;
update public.channels set epg_source='GH:talk_sports',epg_id='UFC.sports' where id='498d0831-0e55-4faf-b812-cea0884aedd0' and epg_id is null and epg_source is null;
update public.channels set image_url='https://raw.githubusercontent.com/nyeinchanaung75299-eng/football-stream-app/0d9b728b84f83d860c927a830838abfb30f57006/public/channel-logos/c6b159f42305c4c8571b59a3.png',image_locked=true where id='5b478e94-89c6-4773-83c5-51485ce026f8' and image_url='https://apkfolder.io/wp-content/uploads/2026/01/EURO-scaled.png';
update public.channels set image_url='https://raw.githubusercontent.com/twitter/twemoji/master/assets/72x72/1f4fa.png',image_locked=true where id='f1984057-a56d-4864-b2a5-b78d5dec8ed3' and image_url='https://apkfolder.io/wp-content/uploads/2026/01/T_Sports_logo.svg_.png';
update public.channels set image_url='https://raw.githubusercontent.com/nyeinchanaung75299-eng/football-stream-app/5ae76dbd696d5a16b6fff5439ea1f41bfdbf8346/public/channel-logos/5e0f86283f938ca80798363d.png',image_locked=true where id='f444f8fb-0738-43a6-9f27-5fc3b95bd021' and image_url='https://apkfolder.io/wp-content/uploads/2026/01/fancode-app-icon-on-transparent-background-free-png.webp';
update public.channels set image_url='https://raw.githubusercontent.com/nyeinchanaung75299-eng/football-stream-app/5ae76dbd696d5a16b6fff5439ea1f41bfdbf8346/public/channel-logos/5e0f86283f938ca80798363d.png',image_locked=true where id='98dd8c3c-c0f3-4394-bccf-5f815cc12965' and image_url='https://apkfolder.io/wp-content/uploads/2026/01/fancode-app-icon-on-transparent-background-free-png.webp';
update public.channels set image_url='https://encrypted-tbn0.gstatic.com/images?q=tbn:ANd9GcRDhwylgqerCtNDhM-gH9EHHryJZiePcdhivw&s',image_locked=true where id='8a00e88d-f0d0-408f-b09e-a0f04f8e2a1f' and image_url='https://apkfolder.io/wp-content/uploads/2026/01/fubo.webp';
update public.channels set image_url='https://encrypted-tbn0.gstatic.com/images?q=tbn:ANd9GcRFQ5kxOJPquc3O-w3gxC6W-DgOQvyr9-Bflg&s',image_locked=true where id='7e0b5866-710a-43b5-86b4-2c73d1d42aaf' and image_url='https://apkfolder.io/wp-content/uploads/2026/01/DPWORLD.png';
update public.channels set image_url='https://encrypted-tbn0.gstatic.com/images?q=tbn:ANd9GcRFQ5kxOJPquc3O-w3gxC6W-DgOQvyr9-Bflg&s',image_locked=true where id='7f39f73b-e035-4ae2-8945-430a4d238a6d' and image_url='https://apkfolder.io/wp-content/uploads/2026/01/DPWORLD.png';
update public.channels set image_url='https://thumb.wikimedia.org/wikipedia/commons/thumb/b/bc/CNBC_2025.svg/250px-CNBC_2025.svg.png',image_locked=true where id='8bed7c76-1bfb-4228-ac59-be4d62d76ac1' and image_url='https://apkfolder.io/wp-content/uploads/2026/01/NBCSports.png';
update public.channels set image_url='https://www.nowtv.now.com/wp-content/uploads/2021/12/Premier-Sports-square.jpg',image_locked=true where id='52f0db6f-3668-4df8-9237-caadd1a50cbd' and image_url='https://apkfolder.io/wp-content/uploads/2026/01/premier-sports.webp';
update public.channels set image_url='https://raw.githubusercontent.com/nyeinchanaung75299-eng/football-stream-app/0d9b728b84f83d860c927a830838abfb30f57006/public/channel-logos/dd64074fdf8430747090c907.png',image_locked=true where id='d463bb46-6f57-4840-b591-e4fa4a78305c' and image_url='https://apkfolder.io/wp-content/uploads/2026/01/sky-sports.png';
update public.channels set image_url='https://logodownload.org/wp-content/uploads/2020/06/sky-sports-logo-0-1.png',image_locked=true where id='6ea7d7f0-943b-40ec-882a-2d2e00644796' and image_url='https://apkfolder.io/wp-content/uploads/2026/01/sky-sports.png';
update public.channels set image_url='https://logodownload.org/wp-content/uploads/2020/06/sky-sports-logo-0-1.png',image_locked=true where id='bcf31e24-ba07-4615-9414-6d1cbc267689' and image_url='https://apkfolder.io/wp-content/uploads/2026/01/sky-sports.png';
update public.channels set image_url='https://logodownload.org/wp-content/uploads/2020/06/sky-sports-logo-0-1.png',image_locked=true where id='cf9e5a3f-ba51-4fbf-a9ea-2674b8f8f521' and image_url='https://apkfolder.io/wp-content/uploads/2026/01/sky-sports.png';
update public.channels set image_url='https://logodownload.org/wp-content/uploads/2020/06/sky-sports-logo-0-1.png',image_locked=true where id='7416d9df-2897-4e8f-a1b0-08ef774000c1' and image_url='https://apkfolder.io/wp-content/uploads/2026/01/sky-sports.png';
update public.channels set image_url='https://logodownload.org/wp-content/uploads/2020/06/sky-sports-logo-0-1.png',image_locked=true where id='5a18b207-2b55-43f5-a154-d87aba1d6e1f' and image_url='https://apkfolder.io/wp-content/uploads/2026/01/sky-sports.png';
update public.channels set image_url='https://images.seeklogo.com/logo-png/42/1/sportv-logo-png_seeklogo-424355.png',image_locked=true where id='a14d8515-8f52-4bfc-99af-f2a790ba1413' and image_url='https://apkfolder.io/wp-content/uploads/2026/01/sport.png';
update public.channels set image_url='https://raw.githubusercontent.com/nyeinchanaung75299-eng/football-stream-app/0d9b728b84f83d860c927a830838abfb30f57006/public/channel-logos/d507c314fab1cfbe715733a6.png',image_locked=true where id='7d12bd9d-dd49-464a-b39f-4e9464bceee6' and image_url='https://apkfolder.io/wp-content/uploads/2026/01/TNT_Sports_2024_vector_logo_black.svg_-scaled.png';
update public.channels set image_url='https://images.seeklogo.com/logo-png/42/1/cricbuzz-logo-png_seeklogo-429413.png',image_locked=true where id='86d4a9a3-c2be-4f0b-b6ce-1c64e2368155' and image_url='https://apkfolder.io/wp-content/uploads/2026/01/cricbuzz.png';
update public.channels set image_url='https://images.seeklogo.com/logo-png/42/1/cricbuzz-logo-png_seeklogo-429413.png',image_locked=true where id='99da1e8b-60db-4af2-bdf8-d948e6122c6d' and image_url='https://apkfolder.io/wp-content/uploads/2026/01/images.png';
update public.channels set image_url='https://images.seeklogo.com/logo-png/42/1/cricbuzz-logo-png_seeklogo-429413.png',image_locked=true where id='a09c0c5a-2deb-4cf8-96a5-37ad90922d50' and image_url='https://apkfolder.io/wp-content/uploads/2026/01/images.png';
update public.channels set image_url='https://raw.githubusercontent.com/nyeinchanaung75299-eng/football-stream-app/5ae76dbd696d5a16b6fff5439ea1f41bfdbf8346/public/channel-logos/5e0f86283f938ca80798363d.png',image_locked=true where id='619e3bc7-38c2-5d40-9c79-6229a0a3a3aa' and image_url='https://raw.githubusercontent.com/sm-monirulislam/Upcoming-and-Live-Sports-Data/main/match_image/Bangladesh%20Vs%20West%20Indies.jpg';
update public.channels set image_url='https://raw.githubusercontent.com/twitter/twemoji/master/assets/72x72/1f4fa.png',image_locked=true where id='e6a00eb5-1d46-5e5d-a658-cb044ee11bc9' and image_url='https://tse4.mm.bing.net/th/id/OIP.wE5Xvtmbix9SPeBu8ruVPwAAAA?pid=Api&P=0&h=220';
update public.channels set image_url='https://raw.githubusercontent.com/nyeinchanaung75299-eng/football-stream-app/5ae76dbd696d5a16b6fff5439ea1f41bfdbf8346/public/channel-logos/5e0f86283f938ca80798363d.png',image_locked=true where id='60c42f35-eb0e-462c-8a9b-8aef55104c7d' and image_url='https://logodownload.org/wp-content/uploads/2016/11/formula-1-logo-0.png';
update public.channels set image_url='https://raw.githubusercontent.com/nyeinchanaung75299-eng/football-stream-app/5ae76dbd696d5a16b6fff5439ea1f41bfdbf8346/public/channel-logos/5e0f86283f938ca80798363d.png',image_locked=true where id='7268b4c3-6ad4-4328-8f2e-91b986f35534' and image_url='https://upload.wikimedia.org/wikipedia/commons/thumb/4/41/Flag_of_India.svg/1280px-Flag_of_India.svg.png';
update public.channels set image_url='https://logodownload.org/wp-content/uploads/2020/06/sky-sports-logo-0-1.png',image_locked=true where id='b713f477-a8d7-4799-87fd-83584c89fd6b' and image_url='https://logos-world.net/wp-content/uploads/2023/07/LaLiga-Logo-500x281.png';
update public.channels set image_url='https://logos.json.schedulesdirect.org/stationLogos/GNLZZGG002P053P.png_dark_360w_270h.png?v=c05b6a1b24844c99be47',image_locked=true where id='ba43b2bb-82e3-422c-ab0c-6ec3b133a9df' and image_url='https://encrypted-tbn0.gstatic.com/images?q=tbn:ANd9GcQySn-j9NaYT3yocBRbA86zxgQLjyDA84a-yKmnH8bT6iRbV2fXSw71Feow';
update public.channels set image_url='https://logos.json.schedulesdirect.org/stationLogos/s134814_dark_360w_270h.png?v=c05b6a1b24844c99be47',image_locked=true where id='7097b8dc-dccd-585b-b6ad-8a373131e61b' and image_url='https://raw.githubusercontent.com/twitter/twemoji/master/assets/72x72/1f4fa.png';
update public.channels set image_url='https://logos.json.schedulesdirect.org/stationLogos/s123433_dark_360w_270h.png?v=c05b6a1b24844c99be47',image_locked=true where id='be7c89a4-4126-5802-9173-91621e410e7b' and image_url='https://raw.githubusercontent.com/twitter/twemoji/master/assets/72x72/1f4fa.png';
update public.channels set image_url='https://logos.json.schedulesdirect.org/stationLogos/s126439_dark_360w_270h.png?v=c05b6a1b24844c99be47',image_locked=true where id='91be8a1c-4277-5f60-ad5f-79b864bd37eb' and image_url='https://raw.githubusercontent.com/twitter/twemoji/master/assets/72x72/1f4fa.png';
update public.channels set image_url='https://logos.json.schedulesdirect.org/stationLogos/s132922_dark_360w_270h.png?v=c05b6a1b24844c99be47',image_locked=true where id='9f9c0785-4e9c-5b84-b4c8-521b18a526b0' and image_url='https://raw.githubusercontent.com/twitter/twemoji/master/assets/72x72/1f4fa.png';
update public.channels set image_url='https://logos.json.schedulesdirect.org/stationLogos/s134889_dark_360w_270h.png?v=c05b6a1b24844c99be47',image_locked=true where id='e377d619-d332-5ddd-a70b-a1224344df70' and image_url='https://raw.githubusercontent.com/twitter/twemoji/master/assets/72x72/1f4fa.png';
update public.channels set image_url='https://raw.githubusercontent.com/twitter/twemoji/master/assets/72x72/1f4fa.png',image_locked=true where id='22fb68ee-65f9-473e-a964-53ed82cb1512' and image_url is null;
update public.channels set image_url='https://raw.githubusercontent.com/twitter/twemoji/master/assets/72x72/1f4fa.png',image_locked=true where id='bcca7356-2aa0-4ef6-8599-8d4ac4c49cda' and image_url is null;
update public.channels set image_url='https://raw.githubusercontent.com/twitter/twemoji/master/assets/72x72/1f4fa.png',image_locked=true where id='9ad17e48-5226-436e-bc3c-83e03fa282b3' and image_url is null;
update public.channels set image_url='https://raw.githubusercontent.com/twitter/twemoji/master/assets/72x72/1f4fa.png',image_locked=true where id='f7f7f4f6-d9cc-4607-87c6-44a29b052c70' and image_url is null;
update public.channels set image_url='https://raw.githubusercontent.com/twitter/twemoji/master/assets/72x72/1f4fa.png',image_locked=true where id='f64698e6-cf3a-4598-a004-8306a0e07bf2' and image_url is null;
update public.channels set image_url='https://logodownload.org/wp-content/uploads/2020/06/sky-sports-logo-0-1.png',image_locked=true where id='f5679ef8-014d-42b7-960d-fba59a065cb8' and image_url is null;
update public.channels set image_url='https://logodownload.org/wp-content/uploads/2020/06/sky-sports-logo-0-1.png',image_locked=true where id='7108847e-a69c-4676-91bb-14dff53ebcb3' and image_url is null;
update public.channels set image_url='https://logodownload.org/wp-content/uploads/2020/06/sky-sports-logo-0-1.png',image_locked=true where id='ccec13e1-f790-4874-9d92-8b451acb9b3a' and image_url is null;
update public.channels set image_url='https://thumb.wikimedia.org/wikipedia/commons/thumb/f/f6/Mbc_Shahid.svg/250px-Mbc_Shahid.svg.png',image_locked=true where id='5f0f3de6-75f0-4cb3-865b-807c01feec6b' and image_url is null;
update public.channels set image_url='https://thumb.wikimedia.org/wikipedia/commons/thumb/f/f6/Mbc_Shahid.svg/250px-Mbc_Shahid.svg.png',image_locked=true where id='54fffbe7-011a-4f91-8f59-18b5a15e4dd7' and image_url is null;
update public.channels set image_url='https://logodownload.org/wp-content/uploads/2020/06/sky-sports-logo-0-1.png',image_locked=true where id='17ade41c-6b94-4ae0-bd9b-453675361b35' and image_url is null;
update public.channels set image_url='https://logodownload.org/wp-content/uploads/2020/06/sky-sports-logo-0-1.png',image_locked=true where id='57f0367b-54f2-4f8b-8615-9c9ad72e5d5b' and image_url is null;
update public.channels set image_url='https://raw.githubusercontent.com/twitter/twemoji/master/assets/72x72/1f4fa.png',image_locked=true where id='8d634d5f-572b-4063-bc27-34917a8c373e' and image_url is null;
update public.channels set name='Premiere 1',name_locked=true,category_locked=true where id='070a4c78-c689-463c-9a09-3f1cdc039030' and name='PREMIRE 1';
update public.channels set name='Premiere 2',name_locked=true,category_locked=true where id='bf11c787-92ae-43c5-aca5-c3dc0b9ce180' and name='PREMIRE 2';
update public.channels set name='Premiere 3',name_locked=true,category_locked=true where id='da7b8505-d88b-4430-8c32-c67ae1e466a4' and name='PREMIRE 3';
update public.channels set name='Premiere 4',name_locked=true,category_locked=true where id='7d234a30-10bc-4310-91f3-be771247f5e1' and name='PREMIRE 4';
update public.channels set name='Premiere 5',name_locked=true,category_locked=true where id='3d9a5ceb-bf53-4a85-876e-5a3e7e4182fa' and name='PREMIRE 5';
update public.channels set name='Premiere 6',name_locked=true,category_locked=true where id='67afcd33-6611-4608-8441-4d170b3c4c87' and name='PREMIRE 6';
update public.channels set name='Premiere 7',name_locked=true,category_locked=true where id='60f0513d-89ee-4209-a4ad-4dcac0876d8e' and name='PREMIRE 7';
update public.channels set name='Premiere 8',name_locked=true,category_locked=true where id='5c35ca00-95c7-4dcf-920e-8acb7f0b7bb4' and name='PREMIRE 8';
update public.channels set name='Premiere 1',name_locked=true,category_locked=true where id='c28dbd50-21a3-4a5f-b3fe-136997c924f8' and name='PREMIERER 1';
update public.channels set name='Premiere 2',name_locked=true,category_locked=true where id='6f5c9701-4ae8-4dc3-a7bc-bb4fb6bfa8fd' and name='PREMIERER 2';
update public.channels set name='Premiere 3',name_locked=true,category_locked=true where id='49c995b2-c030-4a67-9192-86757e0845ad' and name='PREMIERER 3';
update public.channels set name='Premiere 4',name_locked=true,category_locked=true where id='73e9a8e8-a431-46b5-8c31-401683cbf163' and name='PREMIERER 4';
update public.channels set name='Premiere 5',name_locked=true,category_locked=true where id='d255b504-ae3b-48f3-a3d6-69e532b4b77c' and name='PREMIERER 5';
update public.channels set name='beIN Sports English 1',name_locked=true,category_locked=true,epg_display_name='beIN Sports English 1' where id='a319ba19-adc3-4813-bad3-b9c9c7ef25e9' and name='beIN_SPORTS1_ENGLISH_Digital_Mono_EN';
update public.channels set name='beIN Sports English 1',name_locked=true,category_locked=true,epg_display_name='beIN Sports English 1' where id='e47a1764-0139-44fa-8de4-17f938577439' and name='beIN_SPORTS1_ENGLISH_Digital_Mono_EN';
update public.channels set name='beIN Sports English 2',name_locked=true,category_locked=true,epg_display_name='beIN Sports English 2' where id='d71e822d-4562-4cb3-b025-2c453ad59435' and name='beIN_SPORTS2_ENGLISH_Digital_Mono_EN';
update public.channels set name='FOX Sports 4K (NITRO)',name_locked=true,category_locked=true where id='8c80e8a8-f18e-5cb2-b03d-8c0779675b61' and name='FOX SPORTS 4K (NITRO))';
update public.channels set name='Sky Sports LaLiga',name_locked=true,category_locked=true where id='b713f477-a8d7-4799-87fd-83584c89fd6b' and name='Sky Sports Laliga';
update public.channels set name='Sky Sports LaLiga',name_locked=true,category_locked=true where id='cf630aa8-0833-488f-a150-7c22bf0afaa2' and name='Sky Sports Laliga';
update public.channels set name='SporTV SD',name_locked=true,category_locked=true where id='325a3b3a-22ca-412a-84d1-dd8393af4d31' and name='SportV SD';
update public.channels set name='TUDN',name_locked=true,category_locked=true where id='0b4a958c-324c-475e-87b0-f921ad3a19c4' and name='Tudn';
update public.channels set name='CazéTV 2',name_locked=true,category_locked=true where id='5f6db54d-dfca-4a0b-9c77-6bc8ca0aa5e3' and name='Caze TV 2';
update public.channels set name='CazéTV 3',name_locked=true,category_locked=true where id='6da83f88-97aa-4f48-8f25-37189d9d8585' and name='Caze TV 3';
update public.channels set name='CazéTV',name_locked=true,category_locked=true where id='63ea8f0e-c4bd-4103-a41e-7c329d1425fe' and name='CazeTV';
update public.channels set name='CazéTV',name_locked=true,category_locked=true where id='ad920788-fcf2-4ad1-8106-340f5338963e' and name='CazeTV';
update public.channels set name='Eurosport',name_locked=true,category_locked=true where id='0da8b2bb-81f6-41d2-a029-6f939d75b44d' and name='EURO SPORTS';
update public.channels set name='Sky Sports',name_locked=true,category_locked=true where id='00b7d8d7-3e51-4c02-bd5c-d51e8d3cc9ec' and name='skySports';
update public.channels set name='Sky Sports',name_locked=true,category_locked=true where id='e4f3e1b1-09a5-4dfe-a1b9-f4177a676020' and name='skySports';
update public.channels set name='FanCode',name_locked=true,category_locked=true where id='967d8377-5322-43ab-85c2-29c73441e383' and name='Fancode';
update public.channels set name='FanCode',name_locked=true,category_locked=true where id='ff407712-b01b-4ee5-a9e9-f8b41791e469' and name='Fancode';
update public.channels set name='IAD Live',name_locked=true,category_locked=true where id='5a0d2b30-0689-5a6d-937e-75d48d401443' and name='IAD Live vzhzbcmueh';
update public.channels set name='Unknown Channel',name_locked=true,category_locked=true where id='8d634d5f-572b-4063-bc27-34917a8c373e' and name='fknbfdknob';
update public.channels set name='Unknown Channel',name_locked=true,category_locked=true where id='480d00a1-ce03-4705-a97d-c1c19c5d8e22' and name='s0';
update public.channels set name='Cartoon Network',name_locked=true,category_locked=true where id='37730ce2-214d-4811-afd5-04e57ea7a168' and name='CARTOON Network';
update public.channels set name='Nick Jr.',name_locked=true,category_locked=true where id='99770f55-69d6-4874-a1f7-c82a3f4d4e0f' and name='NICK JR';
update public.channels set name='MotoGP Live',name_locked=true,category_locked=true where id='c567f5c7-c47f-4752-a4e3-91819f6652dc' and name='MotoGp Live';
update public.channels set name='F1 TV',name_locked=true,category_locked=true where id='6ab8f81c-a90e-56b8-bb73-50a6ff21767a' and name='F1 tv 🏎️';
update public.channels set name='Sky Sports Premier League',name_locked=true,category_locked=true where id='7416d9df-2897-4e8f-a1b0-08ef774000c1' and name='Sky sports Premier League';
update public.channels set name='São Paulo/SP Premiere 2',name_locked=true,category_locked=true,epg_display_name='São Paulo/SP Premiere 2' where id='decb5056-db9c-539a-84fc-9c3576553d90' and name='São Paulo/SP  Premiere 2';
update public.channels set name='São Paulo/SP Premiere 3',name_locked=true,category_locked=true,epg_display_name='São Paulo/SP Premiere 3' where id='1d9ddc3d-0890-5fc1-968c-25d1d136cfb4' and name='São Paulo/SP  Premiere 3';
update public.channels set name='São Paulo/SP Premiere 4',name_locked=true,category_locked=true,epg_display_name='São Paulo/SP Premiere 4' where id='4a0c44cd-2aa1-50d4-a891-b5736d33ca5b' and name='São Paulo/SP  Premiere 4';
update public.channels set name='São Paulo/SP Premiere 5',name_locked=true,category_locked=true,epg_display_name='São Paulo/SP Premiere 5' where id='21646839-790f-5b60-ac1e-2e702ef0782f' and name='São Paulo/SP  Premiere 5';
update public.channels set name='São Paulo/SP Premiere Clubes',name_locked=true,category_locked=true,epg_display_name='São Paulo/SP Premiere Clubes' where id='2ebccb39-6cf3-5949-9f59-ac20568958ec' and name='São Paulo/SP  Premiere Clubes';
notify pgrst,'reload schema';
