begin;
do $$ begin
 if current_database()<>'nca_security_test' then raise exception 'Disposable database required'; end if;
 if has_table_privilege('authenticated','public.github_source_settings','SELECT')
    or has_function_privilege('anon','public.set_github_source_enabled(text,boolean)','EXECUTE')
    or has_function_privilege('authenticated','public.add_github_source(text,text,jsonb)','EXECUTE')
    or has_function_privilege('authenticated','public.remove_github_source(text)','EXECUTE')
    or has_function_privilege('anon','public.rename_github_source(text,text)','EXECUTE')
    or has_function_privilege('authenticated','public.get_github_source_settings_v2()','EXECUTE')
    or has_function_privilege('authenticated','public.update_github_source_mapping(text,jsonb)','EXECUTE') then
  raise exception 'GitHub settings are accessible outside service role';
 end if;
end $$;
set local role service_role;
do $$
begin
 if (select count(*) from public.get_github_source_settings())<>7 then raise exception 'Built-in sources missing'; end if;
 if not public.add_github_source('example-owner/custom','nnn',null)
    or public.add_github_source('Example-Owner/Custom','nnn',null) then
  raise exception 'Duplicate source accepted';
 end if;
 insert into public.channel_source_catalog(id,provider,kind,name,category,source_file,source_id,revision,event_meta)
 values
 ('github-off-test-nnn',14,'event','NNN sample','Football','sports.json','darkbyte','test','{"source_repository":"sportlive18/NNN"}'),
 ('github-off-test-other',15,'event','Other sample','Football','sports.json','darkbyte','test','{"source_repository":"example-owner/custom"}'),
 ('github-off-test-repository',8,'event','Shared sample','Football','sports.json','repository','test','{"repositories":["sportlive18/NNN","example-owner/custom"]}');
 perform public.set_github_source_enabled('sportlive18/NNN',false);
 if (select count(*) from public.channel_source_catalog where id like 'github-off-test-%' and is_present)<>1
    or (select enabled from public.get_github_source_settings() where repository='sportlive18/NNN') then
  raise exception 'Disabled source remains visible or another source was hidden';
 end if;
 perform public.set_github_source_enabled('sportlive18/NNN',true);
 if not (select enabled from public.get_github_source_settings() where repository='sportlive18/NNN') then
  raise exception 'Source cannot be enabled again';
 end if;
 if (select count(*) from public.get_github_source_settings_v2() where built_in)<>7
    or not public.rename_github_source('EXAMPLE-OWNER/Custom','Source 1') then
  raise exception 'Source label was not saved';
 end if;
 if (select display_name from public.get_github_source_settings_v2() where repository='example-owner/custom') is distinct from 'Source 1'
    or not (select is_present from public.channel_source_catalog where id='github-off-test-other') then
  raise exception 'Rename changed catalog identity';
 end if;
 update public.channel_source_catalog set event_meta = event_meta || '{"source_parser_version":7}'
 where id = 'github-off-test-other';
 if public.update_github_source_mapping('sportlive18/NNN','{"path":"fixtures.json","title":"title"}')
    or not public.update_github_source_mapping('example-owner/custom','{"path":"fixtures.json","title":"title"}') then
  raise exception 'Editing a custom mapping or protecting a built-in mapping failed';
 end if;
 if (select mapping->>'path' from public.github_source_settings where repository='example-owner/custom') is distinct from 'fixtures.json'
    or (select event_meta ? 'source_parser_version' from public.channel_source_catalog where id='github-off-test-other')
    or not (select is_present from public.channel_source_catalog where id='github-off-test-other') then
  raise exception 'Mapping edit did not preserve the visible entry and queue its reparse';
 end if;
 if public.remove_github_source('sportlive18/NNN')<>'built_in'
    or public.remove_github_source('EXAMPLE-OWNER/Custom')<>'removed' then
  raise exception 'Source removal did not respect built-in ownership';
 end if;
 if public.remove_github_source('example-owner/custom')<>'missing'
    or exists(select from public.get_github_source_settings_v2() where repository='example-owner/custom')
    or (select is_present from public.channel_source_catalog where id='github-off-test-other') then
  raise exception 'Removed source remains active or retry was not idempotent';
 end if;
 if not public.add_github_source('example-owner/custom','nnn',null) then
  raise exception 'Removed source cannot be re-added';
 end if;
end $$;
rollback;
