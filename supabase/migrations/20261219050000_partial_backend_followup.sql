-- Partial-backend follow-up: Backend-2/14/22/30.
-- Append-only migration; old APKs keep working (new RPC parameters have
-- defaults, the legacy gateway secret stays accepted until its row is
-- deleted operationally, FCM tokens stay plaintext until a Vault key is
-- seeded -- see docs/BACKEND_OPS_CHECKLIST.md).

-- ---------------------------------------------------------------------------
-- Backend-14: read RPCs accept the read-scoped gateway secret.
-- The previous migration scoped the write RPCs (claim/apply refresh) but
-- the read RPC bodies still checked the legacy 'cloudflare_playback' row
-- directly, so a seeded read secret could not actually be used and the
-- legacy row could never be deleted. Patch each read RPC in place via
-- pg_get_functiondef so later dynamic patches to their bodies (channel
-- overlay, DRM filter, catalogue projection) are preserved verbatim; only
-- the secret check is swapped for private.gateway_secret_ok(p_secret,
-- 'read'), which still dual-accepts the legacy row during rotation.
-- Fail loudly if a body no longer matches the expected check instead of
-- silently leaving a read RPC on the legacy-only check.
-- ---------------------------------------------------------------------------
do $gateway_read$
declare
  routine regprocedure;
  definition text;
  patched text;
begin
  foreach routine in array array[
    'public.get_stream_links_for_gateway(uuid,text)'::regprocedure,
    'public.get_stream_metadata_for_gateway(uuid,text)'::regprocedure,
    'public.get_channel_metadata_for_gateway(uuid,text)'::regprocedure,
    'public.get_repository_metadata_for_gateway(text,text)'::regprocedure,
    'public.get_repository_catalog_page_for_gateway(date,integer,integer,text)'::regprocedure,
    'public.get_viewer_combat_for_gateway(text,text)'::regprocedure
  ] loop
    definition := pg_get_functiondef(routine);
    if position('gateway_secret_ok' in definition) > 0 then
      continue;
    end if;
    patched := regexp_replace(
      definition,
      'if not exists\s*\(\s*select[^;]*?private\.gateway_secrets[^;]*?cloudflare_playback[^;]*?\)\s*then',
      'if not private.gateway_secret_ok(p_secret, ''read'') then',
      'i');
    if patched = definition then
      raise exception 'Gateway read check not found in %; review before applying', routine;
    end if;
    execute patched;
  end loop;
end $gateway_read$;

-- ---------------------------------------------------------------------------
-- Backend-30: cross-isolate maintenance lease.
-- football-score-sync previously guarded overlap with a per-isolate flag,
-- so two Edge isolates could run maintenance concurrently. This lease is
-- claimed/released through service_role-only RPCs; an expired lease may be
-- taken over so a crashed isolate cannot block maintenance forever.
-- ---------------------------------------------------------------------------
create table if not exists nca_private.maintenance_leases (
  name text primary key,
  owner uuid not null,
  expires_at timestamptz not null,
  updated_at timestamptz not null default now()
);
revoke all on table nca_private.maintenance_leases
  from public, anon, authenticated;

create or replace function public.claim_maintenance_lease(
  p_name text, p_owner uuid, p_ttl_seconds integer default 240)
returns boolean language plpgsql security definer set search_path = ''
as $$
declare claimed boolean;
begin
  if p_name is null or p_name !~ '^[a-z0-9][a-z0-9-]{0,63}$'
     or p_owner is null
     or p_ttl_seconds is null or p_ttl_seconds not between 30 and 900 then
    raise exception 'Invalid maintenance lease';
  end if;
  insert into nca_private.maintenance_leases(name, owner, expires_at)
  values (p_name, p_owner, now() + make_interval(secs => p_ttl_seconds))
  on conflict (name) do update
    set owner = excluded.owner,
        expires_at = excluded.expires_at,
        updated_at = now()
    where maintenance_leases.expires_at <= now()
       or maintenance_leases.owner = excluded.owner
  returning true into claimed;
  return coalesce(claimed, false);
end $$;
revoke all on function public.claim_maintenance_lease(text, uuid, integer)
  from public, anon, authenticated;
grant execute on function public.claim_maintenance_lease(text, uuid, integer)
  to service_role;

create or replace function public.release_maintenance_lease(
  p_name text, p_owner uuid)
returns boolean language plpgsql security definer set search_path = ''
as $$
declare released boolean;
begin
  delete from nca_private.maintenance_leases
   where name = p_name and owner = p_owner
  returning true into released;
  return coalesce(released, false);
end $$;
revoke all on function public.release_maintenance_lease(text, uuid)
  from public, anon, authenticated;
grant execute on function public.release_maintenance_lease(text, uuid)
  to service_role;

-- ---------------------------------------------------------------------------
-- Backend-22: FCM tokens hashed for dedup/counts, encrypted at rest once
-- a Vault key is seeded.
-- Broadcasts use the FCM topic and never need token plaintext; only the
-- admin test-device send does. The anon installation RPC receives the
-- token directly, so function-side encryption cannot be added without
-- moving registration behind an Edge Function. Instead the token is
-- encrypted inside the database with pgcrypto using a key held in
-- Supabase Vault ('nca_fcm_token_key', seeded operationally, never in
-- git): a dump of viewer_installations alone then holds only hashes and
-- ciphertext. Until the key is seeded, writes keep the previous plaintext
-- behaviour (hash still populated) so nothing breaks pre-seeding; after
-- seeding, run public.encrypt_viewer_fcm_tokens() once (service_role) to
-- encrypt existing rows, and new writes encrypt automatically.
-- ---------------------------------------------------------------------------
alter table nca_private.viewer_installations
  add column if not exists token_hash text,
  add column if not exists token_ciphertext bytea;
update nca_private.viewer_installations
   set token_hash = encode(extensions.digest(token, 'sha256'), 'hex')
 where token is not null and token_hash is null;
create unique index if not exists viewer_installations_token_hash_idx
  on nca_private.viewer_installations (token_hash)
  where token_hash is not null;

create or replace function nca_private.fcm_token_key()
returns text language plpgsql stable security definer set search_path = ''
as $$
declare key_value text;
begin
  if to_regclass('vault.decrypted_secrets') is null then
    return null;
  end if;
  begin
    execute 'select decrypted_secret from vault.decrypted_secrets'
         || ' where name = ''nca_fcm_token_key'' limit 1'
      into key_value;
  exception when others then
    return null;
  end;
  return nullif(key_value, '');
end $$;
revoke all on function nca_private.fcm_token_key()
  from public, anon, authenticated;

create or replace function public.encrypt_viewer_fcm_tokens()
returns integer language plpgsql security definer set search_path = ''
as $$
declare
  key_value text := nca_private.fcm_token_key();
  encrypted_count integer;
begin
  if key_value is null then
    return 0;
  end if;
  update nca_private.viewer_installations
     set token_ciphertext = extensions.pgp_sym_encrypt(token, key_value),
         token_hash = coalesce(token_hash,
           encode(extensions.digest(token, 'sha256'), 'hex')),
         token = null
   where token is not null;
  get diagnostics encrypted_count = row_count;
  return encrypted_count;
end $$;
revoke all on function public.encrypt_viewer_fcm_tokens()
  from public, anon, authenticated;
grant execute on function public.encrypt_viewer_fcm_tokens() to service_role;

-- If the Vault key was seeded before this migration ran, encrypt now.
select public.encrypt_viewer_fcm_tokens();

-- Backend-2 tightening folded into the token write path: once an
-- installation has a registered secret, ANY token update (including
-- clearing/opt-out, previously allowed unauthenticated) requires it, so a
-- leaked installation UUID cannot silently disable push for that device.
-- Legacy rows (secret_hash null, old APKs) keep UUID-only behaviour.
create or replace function public.note_viewer_installation(
  p_installation_id uuid,
  p_token text default null,
  p_update_token boolean default false,
  p_installation_secret text default null
) returns void language plpgsql security definer set search_path = ''
as $$
declare
  new_token text;
  new_hash text;
  stored_token text;
  stored_hash text;
  stored_ciphertext bytea;
  existing nca_private.viewer_installations;
  secret_ok boolean;
  key_value text;
begin
  if p_installation_id is null then raise exception 'Installation required'; end if;
  perform pg_advisory_xact_lock(hashtextextended(p_installation_id::text, 7));
  select * into existing from nca_private.viewer_installations
    where id = p_installation_id for update;

  if not found then
    if (select count(*) from nca_private.viewer_installations
        where created_at > now() - interval '1 hour') >= 10000 then
      raise exception 'Installation rate limit' using errcode = '54000';
    end if;
  end if;

  secret_ok := existing.secret_hash is null
    or (p_installation_secret is not null
        and existing.secret_hash = encode(
          extensions.digest(p_installation_secret, 'sha256'), 'hex'));

  if p_update_token then
    if not secret_ok then
      raise exception 'Installation secret required' using errcode = '42501';
    end if;
    if p_token is not null then
      new_token := btrim(p_token);
      if char_length(new_token) not between 32 and 4096
         or new_token !~ '^[A-Za-z0-9_:.\-]+$' then
        raise exception 'Invalid messaging token';
      end if;
      new_hash := encode(extensions.digest(new_token, 'sha256'), 'hex');
      -- Token replacement guard (unchanged semantics, now compared by
      -- hash so it also applies when the stored token is encrypted).
      if existing.id is not null and existing.token_hash is not null
         and existing.token_hash <> new_hash
         and existing.token_updated_at > now() - interval '24 hours'
         and existing.last_seen > now() - interval '7 days' then
        new_token := null;
        new_hash := existing.token_hash;
        stored_token := existing.token;
        stored_hash := existing.token_hash;
        stored_ciphertext := existing.token_ciphertext;
      else
        perform pg_advisory_xact_lock(hashtextextended(new_hash, 0));
        update nca_private.viewer_installations
          set token = null, token_hash = null, token_ciphertext = null
          where token_hash = new_hash and id <> p_installation_id;
        key_value := nca_private.fcm_token_key();
        if key_value is not null then
          stored_token := null;
          stored_ciphertext :=
            extensions.pgp_sym_encrypt(new_token, key_value);
        else
          stored_token := new_token;
          stored_ciphertext := null;
        end if;
        stored_hash := new_hash;
      end if;
    end if;
  end if;

  insert into nca_private.viewer_installations as v(
    id, token, token_hash, token_ciphertext, token_updated_at)
  values (p_installation_id, stored_token, stored_hash, stored_ciphertext,
          case when stored_hash is not null then now() end)
  on conflict (id) do update set
    token = case when p_update_token then stored_token else v.token end,
    token_hash = case when p_update_token then stored_hash
                      else v.token_hash end,
    token_ciphertext = case when p_update_token then stored_ciphertext
                            else v.token_ciphertext end,
    token_updated_at = case
      when p_update_token and stored_hash is distinct from v.token_hash
        then now()
      else v.token_updated_at end,
    last_seen = now()
  where p_update_token or v.last_seen < now() - interval '15 minutes'
    or v.last_seen < date_trunc('day', now(), 'Asia/Yangon');
end $$;
revoke all on function public.note_viewer_installation(uuid, text, boolean, text)
  from public;
grant execute on function public.note_viewer_installation(uuid, text, boolean, text)
  to anon, authenticated;

-- Audience: count by hash (plaintext no longer required); decrypt only
-- the single test-device token, and only for service_role callers.
create or replace function public.viewer_push_audience(
  p_test_installation uuid default null)
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
declare
  audience_count bigint;
  test_token text;
  key_value text;
begin
  select count(*) into audience_count
  from nca_private.viewer_installations i
  where i.token_hash is not null
    and i.last_seen > now() - interval '180 days'
    and (p_test_installation is null or i.id = p_test_installation);
  if p_test_installation is not null then
    select i.token into test_token
    from nca_private.viewer_installations i
    where i.id = p_test_installation and i.token_hash is not null
      and i.last_seen > now() - interval '180 days';
    if test_token is null then
      key_value := nca_private.fcm_token_key();
      if key_value is not null then
        begin
          select extensions.pgp_sym_decrypt(i.token_ciphertext, key_value)
            into test_token
          from nca_private.viewer_installations i
          where i.id = p_test_installation
            and i.token_ciphertext is not null
            and i.last_seen > now() - interval '180 days';
        exception when others then
          -- Wrong/rotated Vault key: report no test token instead of
          -- failing the whole audience query (broadcasts use the topic).
          test_token := null;
        end;
      end if;
    end if;
  end if;
  return jsonb_build_object('count', audience_count,
                            'test_token', test_token);
end $$;
revoke all on function public.viewer_push_audience(uuid)
  from public, anon, authenticated;
grant execute on function public.viewer_push_audience(uuid) to service_role;

-- ---------------------------------------------------------------------------
-- Backend-2: forged notification opens. Once an installation has a
-- registered secret, recording an open for it requires that secret (new
-- APKs send it; legacy rows keep the old UUID-only behaviour). The old
-- two-argument signature is replaced by a three-argument one whose last
-- parameter defaults to null, so old APK calls keep working.
-- ---------------------------------------------------------------------------
drop function if exists public.note_viewer_notification_open(uuid, uuid);
create function public.note_viewer_notification_open(
  p_campaign_id uuid,
  p_installation_id uuid,
  p_installation_secret text default null
) returns void language plpgsql security definer set search_path = ''
as $$
begin
  insert into nca_private.viewer_notification_opens(campaign_id, installation_id)
    select c.id, i.id
    from public.viewer_notification_campaigns c,
         nca_private.viewer_installations i
    where c.id = p_campaign_id and i.id = p_installation_id
      and (i.secret_hash is null
           or (p_installation_secret is not null
               and i.secret_hash = encode(
                 extensions.digest(p_installation_secret, 'sha256'), 'hex')))
      and c.state in ('sending', 'accepted')
      and (c.test_installation_id is null or c.test_installation_id = i.id)
      and c.created_at > now() - interval '30 days'
    on conflict do nothing;
end $$;
revoke all on function public.note_viewer_notification_open(uuid, uuid, text)
  from public;
grant execute on function public.note_viewer_notification_open(uuid, uuid, text)
  to anon, authenticated;

notify pgrst, 'reload schema';
