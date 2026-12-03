-- Keep offset-free publisher times separate from confirmed match instants.
do $migration$
declare
 routine regprocedure;
 definition text;
 paged regprocedure := 'public.get_repository_catalog_page_for_gateway(date,integer,integer,text)'::regprocedure;
begin
 foreach routine in array array['public.get_repository_metadata_for_gateway(text,text)'::regprocedure,paged] loop
  definition:=pg_get_functiondef(routine);
  if routine=paged then
   if strpos(definition,$old$'match_time',event_meta->>'kickoff_at',$old$)=0 then raise exception 'Live 2 page projection changed'; end if;
   definition:=replace(definition,$old$'match_time',event_meta->>'kickoff_at',$old$,
    $new$'match_time',event_meta->>'kickoff_at',
    'source_time',left(event_meta->>'source_time',80),
    'source_civil_date',event_meta->>'source_civil_date',
    'source_line_notes',event_meta->'source_line_notes',$new$);
  else
   if strpos(definition,$old$'match_time',c.event_meta->>'kickoff_at',$old$)=0 then raise exception 'Live 2 legacy projection changed'; end if;
   definition:=replace(definition,$old$'match_time',c.event_meta->>'kickoff_at',$old$,
    $new$'match_time',c.event_meta->>'kickoff_at',
    'source_time',left(c.event_meta->>'source_time',80),
    'source_civil_date',c.event_meta->>'source_civil_date',
    'source_line_notes',c.event_meta->'source_line_notes',$new$);
  end if;
  execute definition;
 end loop;
end
$migration$;
notify pgrst,'reload schema';
