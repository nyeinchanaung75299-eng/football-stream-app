create table nca_private.viewer_installations (
  id uuid primary key,
  token text unique,
  last_seen timestamptz not null default now()
);
create index on nca_private.viewer_installations (last_seen desc);
revoke all on nca_private.viewer_installations from public, anon, authenticated;

create table public.viewer_notification_campaigns (
  id uuid primary key,
  actor_id uuid not null,
  title text not null check (char_length(title) between 1 and 80),
  body text not null check (char_length(body) between 1 and 240),
  destination text not null check (destination in ('home','live2')),
  test_installation_id uuid,
  targeted integer not null check (targeted >= 1),
  delivered integer check (delivered >= 0),
  state text not null default 'sending' check (state in ('sending','accepted','failed')),
  created_at timestamptz not null default now()
);
alter table public.viewer_notification_campaigns enable row level security;
revoke all on public.viewer_notification_campaigns from public, anon, authenticated;
grant select, insert, update on public.viewer_notification_campaigns to service_role;

create table nca_private.viewer_notification_opens (
  campaign_id uuid not null references public.viewer_notification_campaigns(id) on delete cascade,
  installation_id uuid not null references nca_private.viewer_installations(id) on delete cascade,
  primary key (campaign_id, installation_id)
);
revoke all on nca_private.viewer_notification_opens from public, anon, authenticated;

create function public.note_viewer_installation(
  p_installation_id uuid,
  p_token text default null,
  p_update_token boolean default false
) returns void language plpgsql security definer set search_path = ''
as $$
declare new_token text;
begin
  if p_installation_id is null then raise exception 'Installation required'; end if;
  if p_update_token and p_token is not null then
    new_token := trim(p_token);
    if char_length(new_token) not between 32 and 4096 or new_token ~ '[[:space:]]' then
      raise exception 'Invalid messaging token';
    end if;
    perform pg_advisory_xact_lock(hashtextextended(new_token, 0));
    update nca_private.viewer_installations
      set token = null where token = new_token and id <> p_installation_id;
  end if;
  insert into nca_private.viewer_installations as v(id, token)
  values(p_installation_id, new_token)
  on conflict (id) do update set
    token = case when p_update_token then excluded.token else v.token end,
    last_seen = now()
  where p_update_token or v.last_seen < now() - interval '1 hour'
    or v.last_seen < date_trunc('day', now(), 'Asia/Yangon');
end $$;
revoke all on function public.note_viewer_installation(uuid,text,boolean) from public;
grant execute on function public.note_viewer_installation(uuid,text,boolean) to anon, authenticated;

create function public.note_viewer_notification_open(p_campaign_id uuid, p_installation_id uuid)
returns void language sql security definer set search_path = ''
as $$
  insert into nca_private.viewer_notification_opens(campaign_id, installation_id)
    select c.id, i.id
    from public.viewer_notification_campaigns c, nca_private.viewer_installations i
    where c.id = p_campaign_id and i.id = p_installation_id
      and c.state in ('sending','accepted')
      and (c.test_installation_id is null or c.test_installation_id = i.id)
      and c.created_at > now() - interval '30 days'
    on conflict do nothing;
$$;
revoke all on function public.note_viewer_notification_open(uuid,uuid) from public;
grant execute on function public.note_viewer_notification_open(uuid,uuid) to anon, authenticated;

create function public.viewer_push_audience(p_test_installation uuid default null)
returns jsonb language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object(
    'count', count(*),
    'test_token', case when p_test_installation is not null then max(i.token) else null end)
  from nca_private.viewer_installations i
  where i.token is not null
    and i.last_seen > now() - interval '180 days'
    and (p_test_installation is null or i.id = p_test_installation);
$$;
revoke all on function public.viewer_push_audience(uuid) from public, anon, authenticated;
grant execute on function public.viewer_push_audience(uuid) to service_role;

create function public.viewer_notification_report()
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
declare
  active jsonb;
  campaigns jsonb;
begin
  if not public.is_admin() then
    raise exception 'Admin access required' using errcode = '42501';
  end if;
  select jsonb_build_object(
    'day', count(*) filter(where last_seen >= date_trunc('day', now(), 'Asia/Yangon')),
    'week', count(*) filter(where last_seen > now() - interval '7 days'),
    'month', count(*)) into active
  from nca_private.viewer_installations where last_seen > now() - interval '30 days';

  select coalesce(jsonb_agg(
      to_jsonb(c) - 'actor_id' - 'test_installation_id' ||
      jsonb_build_object('test', c.test_installation_id is not null,
        'opened',(select count(*) from nca_private.viewer_notification_opens o where o.campaign_id = c.id))
      order by c.created_at desc, c.id desc), '[]'::jsonb)
  into campaigns
  from (select * from public.viewer_notification_campaigns order by created_at desc, id desc limit 50) c;
  return jsonb_build_object('active', active, 'campaigns', campaigns);
end $$;
revoke all on function public.viewer_notification_report() from public, anon;
grant execute on function public.viewer_notification_report() to authenticated;

create function nca_private.record_notification_activity()
returns trigger language plpgsql security definer set search_path = ''
as $$
begin
  if new.state = 'accepted' and old.state is distinct from new.state then
    insert into public.admin_activity_history(actor_id, action, object_id)
    values (new.actor_id,
      case when new.test_installation_id is null then 'Viewer notification sent' else 'Test notification sent' end,
      new.title);
  end if;
  return null;
end $$;
revoke all on function nca_private.record_notification_activity() from public, anon, authenticated;
create trigger record_viewer_notification_activity
after update of state on public.viewer_notification_campaigns
for each row execute function nca_private.record_notification_activity();
