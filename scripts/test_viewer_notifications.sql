begin;

set local role anon;
do $$
begin
  if has_function_privilege('public.viewer_push_audience(uuid)', 'execute')
    or has_function_privilege('public.viewer_notification_report()', 'execute')
    or has_table_privilege('public.viewer_notification_campaigns', 'select') then
    raise exception 'Viewer can access Admin notification data';
  end if;
  perform public.note_viewer_installation(
    '7ee47c38-bc76-40a0-a29d-18100c2bc182', repeat('a',64), true);
end $$;
reset role;

update nca_private.viewer_installations
set last_seen = now() - interval '20 minutes'
where id = '7ee47c38-bc76-40a0-a29d-18100c2bc182';
set local role anon;
select public.note_viewer_installation('7ee47c38-bc76-40a0-a29d-18100c2bc182');
reset role;
do $$
begin
  if not exists (
    select from nca_private.viewer_installations
    where id = '7ee47c38-bc76-40a0-a29d-18100c2bc182'
      and last_seen = now() and token = repeat('a', 64)
  ) then
    raise exception 'A returning Viewer did not refresh activity or lost its token';
  end if;
end $$;

insert into public.viewer_notification_campaigns
    (id, actor_id, title, body, destination, test_installation_id, targeted)
values ('cc23cff7-fdbc-457d-bfea-ca4ca17d4cf3',
        'e9baec9f-686d-46c2-8c11-0aed23eb13a9',
        'Preview', 'Test', 'live2', '7ee47c38-bc76-40a0-a29d-18100c2bc182', 1);

set local role anon;
select public.note_viewer_installation('9a80496e-e3c4-4565-bdc1-57942db96698');
select public.note_viewer_notification_open('cc23cff7-fdbc-457d-bfea-ca4ca17d4cf3',
    '9a80496e-e3c4-4565-bdc1-57942db96698');
select public.note_viewer_notification_open('cc23cff7-fdbc-457d-bfea-ca4ca17d4cf3',
    '7ee47c38-bc76-40a0-a29d-18100c2bc182');
select public.note_viewer_notification_open('cc23cff7-fdbc-457d-bfea-ca4ca17d4cf3',
    '7ee47c38-bc76-40a0-a29d-18100c2bc182');
reset role;

update public.viewer_notification_campaigns set state='accepted'
where id='cc23cff7-fdbc-457d-bfea-ca4ca17d4cf3';
do $$
begin
  if (select count(*) from nca_private.viewer_notification_opens
      where campaign_id='cc23cff7-fdbc-457d-bfea-ca4ca17d4cf3') <> 1 then
    raise exception 'Test notification opens were not scoped and deduplicated';
  end if;
  if (select count(*) from public.admin_activity_history
      where actor_id='e9baec9f-686d-46c2-8c11-0aed23eb13a9'
      and action='Test notification sent') <> 1 then
    raise exception 'Accepted notification missing from Admin history';
  end if;
end $$;
rollback;
