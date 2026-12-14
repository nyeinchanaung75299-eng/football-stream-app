create table public.admin_activity_history (
  id bigint generated always as identity primary key,
  actor_id uuid not null,
  action text not null,
  object_id text not null,
  created_at timestamptz not null default now()
);

alter table public.admin_activity_history enable row level security;
revoke all on public.admin_activity_history from anon, authenticated;
grant select on public.admin_activity_history to authenticated;
create policy "Admins read activity"
  on public.admin_activity_history for select to authenticated
  using ((select public.is_admin()));
create index on public.admin_activity_history (created_at desc, id desc);

create function nca_private.record_admin_activity()
returns trigger language plpgsql security definer set search_path = ''
as $$
declare
  actor uuid := public.nca_authenticated_profile_id();
  operation text;
  subject text;
begin
  if actor is null or not public.is_admin() then return null; end if;
  case tg_table_name
    when 'matches' then
      if tg_op = 'DELETE' then
        operation := 'Match deleted';
        subject := old.home_team || ' vs ' || old.away_team;
      elsif new.publish_state = 'published' and
          (tg_op = 'INSERT' or old.publish_state is distinct from 'published') then
        operation := 'Match published';
        subject := new.home_team || ' vs ' || new.away_team;
      elsif tg_op = 'UPDATE' and new.deleted_at is distinct from old.deleted_at
          and new.deleted_at is not null then
        operation := 'Match removed';
        subject := new.home_team || ' vs ' || new.away_team;
      end if;
    when 'stream_links' then
      if new.is_active is false and old.is_active is distinct from new.is_active then
        operation := 'Line disabled';
        subject := new.id::text;
      end if;
    when 'github_source_settings' then
      if tg_op = 'DELETE' then
        operation := 'GitHub source removed';
        subject := old.repository;
      elsif tg_op = 'INSERT' or
          (new.enabled, new.mapping, new.display_name, new.priority)
          is distinct from (old.enabled, old.mapping, old.display_name, old.priority) then
        operation := 'GitHub source settings changed';
        subject := new.repository;
      end if;
  end case;
  if operation is not null then
    insert into public.admin_activity_history (actor_id, action, object_id)
      values (actor, operation, coalesce(subject, ''));
  end if;
  return null;
end $$;
revoke all on function nca_private.record_admin_activity() from public, anon, authenticated;

create trigger admin_activity_matches
after insert or update or delete on public.matches
for each row execute function nca_private.record_admin_activity();
create trigger admin_activity_stream_links
after update of is_active on public.stream_links
for each row execute function nca_private.record_admin_activity();
create trigger admin_activity_github_sources
after insert or update of enabled, mapping, display_name, priority or delete
on public.github_source_settings for each row execute function nca_private.record_admin_activity();

create function public.update_admin_match_lines(p_match_id uuid, p_lines jsonb)
returns integer language plpgsql security invoker set search_path = ''
as $$
declare
  requested integer;
  matched integer;
begin
  if not public.is_admin() then
    raise exception 'Admin access required' using errcode = '42501';
  end if;
  if p_match_id is null or jsonb_typeof(p_lines) is distinct from 'array' then
    raise exception 'Expected a match and line changes' using errcode = '22023';
  end if;
  requested := jsonb_array_length(p_lines);
  if requested < 1 or requested > 250 then
    raise exception 'Select between 1 and 250 lines' using errcode = '22023';
  end if;
  perform 1 from public.matches where id = p_match_id and deleted_at is null for update;
  if not found then raise exception 'Match unavailable'; end if;

  with edits as (
    select * from jsonb_to_recordset(p_lines) as x(
      id uuid, was_active boolean, was_order integer, active boolean, sort_order integer)
  ), locked as materialized (
    select s.id, x.active, x.sort_order
    from public.stream_links s join edits x on x.id = s.id
    where s.match_id = p_match_id
      and s.is_active is not distinct from x.was_active
      and s.sort_order is not distinct from x.was_order
      and x.active is not null and x.sort_order between 0 and 249
    order by s.id for update of s
  )
  update public.stream_links s set is_active = l.active, sort_order = l.sort_order
  from locked l where s.id = l.id;
  get diagnostics matched = row_count;
  if matched <> requested then
    raise exception 'Lines changed while editing. Refresh and retry' using errcode = '40001';
  end if;
  return matched;
end $$;
revoke all on function public.update_admin_match_lines(uuid, jsonb) from public, anon;
grant execute on function public.update_admin_match_lines(uuid, jsonb) to authenticated;
