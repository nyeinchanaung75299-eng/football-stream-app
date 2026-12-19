-- Regression hardening after the 2026-12-19 database outage: every RLS
-- policy evaluation calls is_admin(), including anonymous Viewer reads.
-- Give anonymous/no-session callers an immediate false instead of running
-- the full admin-session check (auth.sessions + profiles joins), and make
-- the identity helpers short-circuit in PL/pgSQL so the Firebase branch is
-- never evaluated for ordinary Supabase/anonymous tokens. Behaviour for a
-- real admin session is unchanged.

create or replace function public.nca_authenticated_profile_id()
returns uuid
language plpgsql
stable
set search_path = ''
as $function$
declare
  jwt jsonb := auth.jwt();
begin
  if jwt is null then
    return null;
  end if;
  if jwt ->> 'iss' like 'https://securetoken.google.com/%' then
    return public.nca_admin_profile_id();
  end if;
  if (jwt ->> 'sub') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    return (jwt ->> 'sub')::uuid;
  end if;
  return null;
end;
$function$;

revoke all on function public.nca_authenticated_profile_id() from public;
grant execute on function public.nca_authenticated_profile_id()
  to anon, authenticated, service_role;

create or replace function public.is_admin()
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  jwt jsonb := auth.jwt();
begin
  -- Anonymous Viewer traffic has no user session: never an admin, and
  -- never worth a session/profile lookup on the hot RLS path.
  if jwt is null
     or coalesce(jwt ->> 'role', '') = 'anon'
     or ((jwt ->> 'sub') is null
         and coalesce(jwt ->> 'iss', '') not like 'https://securetoken.google.com/%') then
    return false;
  end if;
  return public.check_source_match_admin_session() = 'admin';
end;
$function$;

revoke all on function public.is_admin() from public;
grant execute on function public.is_admin()
  to anon, authenticated, service_role;

-- is_admin() (security definer) calls this for authenticated callers;
-- allow anon to execute it too so the check returns a clean
-- 'invalid_session' instead of a permission error if reached directly.
grant execute on function public.check_source_match_admin_session()
  to anon, authenticated, service_role;
