-- Partial-backend follow-up: gateway legacy dual-accept endgame (B3-03).
-- Append-only; safe to apply while only the legacy 'cloudflare_playback'
-- row exists (nothing is expired or deleted here). What changes:
--   1. private.gateway_secret_ok rejects unknown scopes and requires a
--      scoped row's name and scope to agree, so a mis-seeded row (name
--      ..._read with scope 'write', or an arbitrary name with a scope)
--      can no longer satisfy both scopes. Rows seeded per
--      docs/BACKEND_OPS_CHECKLIST.md section 2 already agree.
--   2. public.gateway_secret_status() (service_role only) reports which
--      gateway rows exist, their scope/expiry, and whether the legacy
--      row is still accepted -- never hashes -- so the operator can
--      verify rotation state before ending dual-accept.
--   3. public.set_gateway_legacy_deadline(p_until) (service_role only)
--      stamps expires_at on the legacy row, but refuses until unexpired
--      read AND write scoped rows exist and the deadline is at least
--      one hour out. That turns "delete the legacy row and hope" into a
--      guarded, reversible-until-the-deadline step: after the deadline
--      gateway_secret_ok stops accepting the legacy secret on its own.

create or replace function private.gateway_secret_ok(p_secret text, p_scope text)
returns boolean language sql stable security definer set search_path = ''
as $$
  select p_scope in ('read', 'write') and exists (
    select 1 from private.gateway_secrets s
    where s.secret_hash = encode(
            extensions.digest(coalesce(p_secret, ''), 'sha256'), 'hex')
      and (s.expires_at is null or s.expires_at > now())
      and (s.name = 'cloudflare_playback'  -- legacy dual-accept window
           or (s.name = 'cloudflare_playback_' || p_scope
               and (s.scope is null or s.scope = p_scope)))
  );
$$;
revoke all on function private.gateway_secret_ok(text, text)
  from public, anon, authenticated;

create or replace function public.gateway_secret_status()
returns table (
  name text,
  scope text,
  key_id text,
  expires_at timestamptz,
  updated_at timestamptz,
  is_legacy boolean,
  accepted_now boolean
)
language sql stable security definer set search_path = ''
as $$
  select s.name, s.scope, s.key_id, s.expires_at, s.updated_at,
         s.name = 'cloudflare_playback',
         s.expires_at is null or s.expires_at > now()
  from private.gateway_secrets s
  order by s.name;
$$;
revoke all on function public.gateway_secret_status()
  from public, anon, authenticated;
grant execute on function public.gateway_secret_status() to service_role;

create or replace function public.set_gateway_legacy_deadline(p_until timestamptz)
returns timestamptz
language plpgsql security definer set search_path = ''
as $$
begin
  if p_until is null or p_until < now() + interval '1 hour' then
    raise exception 'Legacy deadline must be at least 1 hour in the future';
  end if;
  if not exists (
    select 1 from private.gateway_secrets s
    where s.name = 'cloudflare_playback_read'
      and (s.scope is null or s.scope = 'read')
      and (s.expires_at is null or s.expires_at > p_until)
  ) or not exists (
    select 1 from private.gateway_secrets s
    where s.name = 'cloudflare_playback_write'
      and (s.scope is null or s.scope = 'write')
      and (s.expires_at is null or s.expires_at > p_until)
  ) then
    raise exception 'Seed unexpired read and write gateway rows before '
      'setting a legacy deadline';
  end if;
  update private.gateway_secrets
     set expires_at = p_until, updated_at = now()
   where name = 'cloudflare_playback';
  if not found then
    raise exception 'No legacy gateway row to expire';
  end if;
  return p_until;
end $$;
revoke all on function public.set_gateway_legacy_deadline(timestamptz)
  from public, anon, authenticated;
grant execute on function public.set_gateway_legacy_deadline(timestamptz)
  to service_role;
