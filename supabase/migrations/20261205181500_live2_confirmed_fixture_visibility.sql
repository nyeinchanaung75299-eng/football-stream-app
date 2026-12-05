-- Show a finished fixture for three hours after its recorded end.
-- When the source has no finish event, use the existing three-hour estimate.
create or replace view public.repository_confirmed_catalog with (security_invoker = true) as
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
 end;

notify pgrst, 'reload schema';
