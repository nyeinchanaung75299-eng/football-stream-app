-- Apply the same live session check to RLS and Admin RPCs as source imports.
create or replace function public.is_admin()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select public.check_source_match_admin_session() = 'admin';
$$;
