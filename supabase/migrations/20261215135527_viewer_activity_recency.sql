create or replace function public.note_viewer_installation(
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
  where p_update_token or v.last_seen < now() - interval '15 minutes'
    or v.last_seen < date_trunc('day', now(), 'Asia/Yangon');
end $$;

create or replace function public.viewer_notification_report()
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
    'month', count(*),
    'last_seen_at', (select max(last_seen) from nca_private.viewer_installations))
    into active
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
