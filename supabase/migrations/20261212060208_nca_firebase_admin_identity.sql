create schema if not exists nca_private;

create table if not exists nca_private.firebase_admin_identity (
  issuer text not null,
  subject text not null,
  profile_id uuid not null references public.profiles(id) on delete cascade,
  primary key (issuer, subject)
);

revoke all on schema nca_private from public, anon, authenticated;
revoke all on nca_private.firebase_admin_identity from public, anon, authenticated;

-- PostgREST verifies the caller's token before supplying auth.jwt().
-- An independently registered Firebase user has no NCA Admin privileges
-- until the trusted issuer and exact subject are bound to a current admin.
create or replace function public.nca_admin_profile_id()
returns uuid
language sql
stable
security definer
set search_path = ''
as $function$
  with token as (select auth.jwt() as jwt)
  select p.id
  from token
  join nca_private.firebase_admin_identity b
    on b.issuer = token.jwt ->> 'iss'
    and b.subject = token.jwt ->> 'sub'
  join public.profiles p on p.id = b.profile_id
  join auth.users u on u.id = p.id
  where token.jwt ->> 'iss' = 'https://securetoken.google.com/nca-admin'
    and token.jwt ->> 'aud' = 'nca-admin'
    and token.jwt ->> 'role' = 'authenticated'
    and p.role = 'admin'
    and u.deleted_at is null
    and (u.banned_until is null or u.banned_until <= now());
$function$;

revoke all on function public.nca_admin_profile_id() from public, anon, authenticated;
grant execute on function public.nca_admin_profile_id() to authenticated;
