-- A partial refresh can retain a source variant without writing its marker.
-- Hide that card after its eligible MPD lines are present on a unique timed fixture.
create or replace view public.repository_confirmed_catalog with (security_invoker = true) as
with timed as materialized (
 select c.*
 from public.repository_current_catalog c
 left join lateral (
  select min(r.finished_at) as finished_at
  from public.repository_fixture_retention r
  where r.entry_id=c.id or r.fixture_key=c.event_meta->>'fixture_key'
 ) recorded on c.event_meta->>'source_finished'='true'
 where nullif(c.event_meta->>'live2_anchor_id','') is null
 and case
  when c.event_meta->>'kickoff_at' ~ '(Z|[+-][0-9]{2}:?[0-9]{2})$'
   and pg_input_is_valid(c.event_meta->>'kickoff_at','timestamp with time zone')
  then case
   when c.event_meta->>'source_finished'='true' then coalesce(
    recorded.finished_at,
    case when pg_input_is_valid(c.event_meta->>'finished_at','timestamp with time zone')
     then (c.event_meta->>'finished_at')::timestamptz end,
    c.updated_at
   ) > statement_timestamp()-interval '3 hours'
   else (c.event_meta->>'kickoff_at')::timestamptz > statement_timestamp()-interval '6 hours'
  end
  else false
 end
), keyed as materialized (
 select c.id,
  lower(btrim(c.event_meta->>'league')) league,
  nullif(lower(btrim(c.event_meta->>'home_team')),'') home_name,
  nullif(lower(btrim(c.event_meta->>'away_team')),'') away_name,
  substring(c.event_meta->>'home_logo_url' from '^https://img[.]sofascore[.]com/api/v1/team/([0-9]+)/image(?:[?].*)?$') home_id,
  substring(c.event_meta->>'away_logo_url' from '^https://img[.]sofascore[.]com/api/v1/team/([0-9]+)/image(?:[?].*)?$') away_id,
  ((c.event_meta->>'kickoff_at')::timestamptz at time zone 'Asia/Yangon')::date match_day
 from timed c
), anchors as (
 select min(id) id,home_id,away_id,home_name,away_name,match_day
 from keyed
 where league<>'' and league not in ('football','soccer','live sports','live events')
   and home_id<>away_id
 group by home_id,away_id,home_name,away_name,match_day
 having count(*)=1
)
select t.*
from timed t
where not exists (
 select from keyed k join anchors a using (home_id,away_id,home_name,away_name,match_day)
 join timed confirmed on confirmed.id=a.id
 where k.id=t.id and k.league in ('football','soccer','live sports','live events')
 and not exists (
  select from jsonb_array_elements(t.streams) extra
  where extra->>'stream_type'='dash' and coalesce(extra->>'configuration_status','')<>'requires_drm'
   and not exists (
    select from jsonb_array_elements(confirmed.streams) saved
    where saved->>'stream_type'='dash' and coalesce(saved->>'configuration_status','')<>'requires_drm'
     and public.channel_mpd_identity(saved->>'stream_url')=public.channel_mpd_identity(extra->>'stream_url')
     and lower(coalesce(saved->>'key_id',''))=lower(coalesce(extra->>'key_id',''))
     and lower(coalesce(saved->>'key_data',''))=lower(coalesce(extra->>'key_data',''))
   )
 )
);
notify pgrst, 'reload schema';
