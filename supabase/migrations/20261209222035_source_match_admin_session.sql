-- Authorize the private source catalogue with the current PostgREST session.
create or replace function public.check_source_match_admin_session()
returns text
language sql
stable
security definer
set search_path = ''
as $function$
  select case
    when auth.uid() is null or not exists (
      select 1
      from auth.sessions as session
      join auth.users as account on account.id = session.user_id
      where session.id = case
        when (auth.jwt() ->> 'session_id') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
          then (auth.jwt() ->> 'session_id')::uuid
      end
        and session.user_id = auth.uid()
        and (session.not_after is null or session.not_after > now())
        and account.deleted_at is null
        and not coalesce(account.is_anonymous, false)
        and (account.banned_until is null or account.banned_until <= now())
    ) then 'invalid_session'
    when exists (
      select 1 from public.profiles as profile
      where profile.id = auth.uid() and profile.role = 'admin'
    ) then 'admin'
    else 'forbidden'
  end;
$function$;

revoke all on function public.check_source_match_admin_session() from public, anon;
grant execute on function public.check_source_match_admin_session() to authenticated;
