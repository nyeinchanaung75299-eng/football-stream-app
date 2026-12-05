-- Keep undated source records available to Repository sync and manual fixture import.
create view public.repository_confirmed_catalog with (security_invoker = true) as
 select * from public.repository_current_catalog
 where event_meta->>'kickoff_at' ~ '(Z|[+-][0-9]{2}:?[0-9]{2})$'
   and pg_input_is_valid(event_meta->>'kickoff_at', 'timestamp with time zone');

revoke all on public.repository_confirmed_catalog from public, anon, authenticated;
grant select on public.repository_confirmed_catalog to service_role;

-- Both versions of the Live 2 listing use the same confirmed catalogue.
do $migration$
declare
 routine regprocedure;
 definition text;
begin
 foreach routine in array array[
  'public.get_repository_metadata_for_gateway(text,text)'::regprocedure,
  'public.get_repository_catalog_page_for_gateway(date,integer,integer,text)'::regprocedure
 ] loop
  definition := pg_get_functiondef(routine);
  if strpos(definition, 'from public.repository_current_catalog c where c.is_present') = 0 then
   raise exception 'Live 2 catalogue projection changed';
  end if;
  execute replace(definition,
   'from public.repository_current_catalog c where c.is_present',
   'from public.repository_confirmed_catalog c where c.is_present');
 end loop;
end
$migration$;
notify pgrst, 'reload schema';
