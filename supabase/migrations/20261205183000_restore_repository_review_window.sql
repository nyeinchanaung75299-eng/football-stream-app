-- Tools retains the original Repository review window.
-- Pick Big Matches and Live 2 use repository_confirmed_catalog,
-- which applies the narrower window independently.
do $migration$
declare definition text;
begin
 definition := pg_get_viewdef('public.repository_current_catalog'::regclass,true);
 if strpos(definition,$old$'03:00:00'::interval$old$)=0
    or strpos(definition,$old$'06:00:00'::interval$old$)=0 then
  raise exception 'Repository display window changed';
 end if;
 definition := replace(definition,$old$'06:00:00'::interval$old$,$new$'09:00:00'::interval$new$);
 definition := replace(definition,$old$'03:00:00'::interval$old$,$new$'06:00:00'::interval$new$);
 execute 'create or replace view public.repository_current_catalog with (security_invoker = true) as '||definition;
end
$migration$;
notify pgrst, 'reload schema';
