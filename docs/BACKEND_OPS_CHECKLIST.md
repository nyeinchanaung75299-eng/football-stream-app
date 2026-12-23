# Backend ops checklist (deploy-time secrets & rotation)

Code for Backend-2/3/5/7/9/13/14/18/19/22/30 is in the repo; the items
below are the operational steps that cannot be committed. **Never commit
secret values.** Generate each secret with a password manager / CSPRNG
(at least 32 random bytes, hex or base64) and store it only in the named
secret store. Order matters where stated.

Status 2026-12-21 (see `docs/AUDIT2_OWNER_DECISIONS.md`): relay signing
(§3), per-function cron secrets + shared `CRON_SECRET` deletion (§4),
`MONITOR_ENCRYPTION_KEY` (§4) and the FCM Vault key + encryption (§5)
are DONE live. Feed sync auth uses GitHub OIDC (no shared secret pairing
needed; `FEED_SYNC_SECRET` remains an optional alternative). Still open:
gateway read/write rotation (§2 — do it only after the
`PLAYBACK_SESSION_SECRET` code deploys, B2-11), and private-backup
activation (GitHub secrets + feed cleanup, T10).

## 1. Database migrations (first)

Apply in filename order, before or with the function/Worker deploys
(code has pre-migration fallbacks where relevant):

1. `20261219040000_backend_hardening.sql` (if not already applied)
2. All later migrations in filename order, including
   `20261221110000_audit3_backend.sql` (installation bucket/global cap,
   cron config-error log, reminder cadence */5, bucket cleanup cron).
3. `20261219050000_partial_backend_followup.sql`
   (Backend-14 read RPCs, Backend-30 maintenance lease, Backend-22 FCM
   token hash/encryption, Backend-2 open/token-clear secret checks)

Verify with the database CI replay (`check-database.yml`) before
applying to production.

## 2. Gateway read/write secrets (Backend-14)

The legacy `cloudflare_playback` row is dual-accepted by both scopes
until deleted, so this rotation has no downtime window:

1. Generate two different secrets: `<READ>` and `<WRITE>`.
2. Seed hashes only (SQL editor / service role, not git):
   ```sql
   insert into private.gateway_secrets(name, secret_hash, scope, key_id)
   values
     ('cloudflare_playback_read',
      encode(extensions.digest('<READ>', 'sha256'), 'hex'), 'read', '2026-12'),
     ('cloudflare_playback_write',
      encode(extensions.digest('<WRITE>', 'sha256'), 'hex'), 'write', '2026-12')
   on conflict (name) do update
     set secret_hash = excluded.secret_hash, scope = excluded.scope,
         key_id = excluded.key_id, expires_at = null;
   ```
3. Worker secrets: set `PLAYBACK_BACKEND_WRITE_SECRET=<WRITE>` first,
   deploy, verify imported-source refresh still works.
4. Worker secrets: set `PLAYBACK_BACKEND_SECRET=<READ>` (this is the
   read secret everywhere: stream/channel/repository/combat metadata
   RPCs and the soco-links gateway header), deploy, verify match,
   channel, Live 2 and combat stream lists load.
5. Only after step 4 verifies, end dual-accept:
   ```sql
   delete from private.gateway_secrets where name = 'cloudflare_playback';
   ```
   Do not delete it before step 4: pre-rotation Workers still present
   the legacy secret.
6. Rotate later by seeding a new `key_id` row, switching the Worker
   secret, then deleting the old row (or setting its `expires_at`).

## 3. Relay signing (Backend-9)

Same value in both places; set Vercel first is safe either way because
unsigned relay traffic keeps the shared bucket until the Worker secret
exists, and signed traffic is only trusted once both sides match.

- Vercel project env: `RELAY_SIGNING_SECRET=<generated>`
- Cloudflare Worker secret: `RELAY_SIGNING_SECRET=<same value>`

After both are set, unsigned "relay" claims get the direct per-IP limit
(spoofing the relay UA gains nothing) and real relayed users get
per-client-IP buckets instead of the shared-egress bucket. Global
(non-per-isolate) limiting still needs Cloudflare WAF / Rate Limiting
rules or a Durable Object — an account/spend decision, not code.

## 4. Edge Function secrets

Set with `supabase secrets set` (or dashboard). `SUPABASE_URL`,
`SUPABASE_ANON_KEY` and `SUPABASE_SERVICE_ROLE_KEY` are provided by the
platform; do not copy the service-role key anywhere else (never in apps).

| Secret | Function(s) | Caller to update | Order |
|---|---|---|---|
| `FEED_SYNC_SECRET` | `public-feed-lines` | GitHub Actions secret `FEED_SYNC_SECRET` (sync-public-feed workflow sends `x-feed-sync-secret`) | Set the GitHub secret **first** (script sends the header, function ignores it while unset), then the function secret. Until both are set the endpoint is throttled/cached but unauthenticated. |
| `SCORE_SYNC_CRON_SECRET` | `football-score-sync` | Wherever the cron is scheduled (pg_cron/dashboard): header `x-cron-secret` | Set function secret, then switch the cron header value. |
| `STREAM_HEALTH_CRON_SECRET` | `stream-health` | Same cron scheduler: header `x-cron-secret` | Set function secret, then switch the cron header value. |
| `MONITOR_ENCRYPTION_KEY` | `system-monitor` | — | Set before reconnecting providers; new writes become v2, v1 rows re-encrypt on read. |
| `MONITOR_ENCRYPTION_KEY_OLD` | `system-monitor` | — | Only during a `MONITOR_ENCRYPTION_KEY` rotation: old value here, new value in `MONITOR_ENCRYPTION_KEY`, remove `_OLD` after all providers reconnect/read once. |

After both per-function cron secrets are live and verified, remove the
shared `CRON_SECRET` function secret so one leak no longer authorizes
both maintenance functions (Backend-13). Secret-guessing now emits a
structured `secret_failure_threshold` error log (scope + count only);
point a log alert at that event name.

## 5. FCM token encryption key (Backend-22)

1. Seed a generated key in Supabase Vault (SQL editor, not git):
   ```sql
   select vault.create_secret('<generated>', 'nca_fcm_token_key',
                              'FCM token encryption at rest');
   ```
2. Encrypt existing rows once (service role):
   ```sql
   select public.encrypt_viewer_fcm_tokens();
   ```
   Returns the number of rows encrypted (0 while no key is seeded).
3. New token writes encrypt automatically; audience counts use the
   token hash, and only the admin test-device token is decrypted
   (service-role RPC). Broadcasts use the FCM topic and never decrypt.
4. Key rotation: there is no dual-key decrypt for tokens. To rotate,
   first null `token_ciphertext` is **not** safe (tokens would be lost
   until devices re-register, which they do on next app open/token
   sync). Prefer keeping the Vault key stable; if it must rotate,
   accept test-send unavailability until devices re-sync, or decrypt
   with the old key and re-encrypt in one maintenance transaction
   before replacing the Vault secret.

## 6. ClearKey legacy rollout (Backend-3)

- Default (no env): stream lists carry `has_clearkey` +
  `clearkey_license_url`, never inline `key_data`. New APKs play
  ClearKey lines via the session license endpoint; old APKs cannot
  play ClearKey lines (non-ClearKey lines unaffected).
- Checklist #40 (remain-web-backend): the `LEGACY_CLEARKEY_INLINE`
  rollback is **closed in code** — the env var no longer does
  anything and `key_data` is always null in list responses. It
  defaulted off and current Viewer/Admin/web/iOS fetch the license
  URL; old APKs lose ClearKey lines only and must update. If the var
  is still set on the Worker it is inert; delete it for clarity.
- Rotate ClearKey pairs that were previously exposed inline; treat
  them as compromised. True DRM (Widevine/FairPlay) is not implemented.

## 7. Vercel (Backend-18)

- No new routes or invocations; `maxDuration` stays 180s on the single
  `api/proxy.js` function because continuous FLV through the fallback
  needs it, and per-route durations would require extra functions.
- Optional account-level step: Vercel WAF / rate-limit rules on
  `/auth/v1/*` and `/rest/v1/*` (plan-dependent). In-code per-IP caps
  already bound abuse without affecting the gated fallback routing.
  #76 free alternative in code: aggregate `/p/` byte budget
  (192MB/min per token+IP, `RELAY_MEDIA_BYTES_PER_MINUTE` tunable),
  empty-IP credentialed buckets at x2 (not public x8), and the
  Worker's free per-location Rate Limiting bindings on forwarded
  public routes. A truly shared relay limiter still needs Vercel
  WAF or an external KV account — owner/paid, not code; per-isolate
  limits multiply across isolates by design on the free plan.

## 8. Playback token TTL (Backend-5, design note)

Sessions stay at a 2h cap with per-token concurrency/IP/byte budgets.
A 10–15 minute TTL needs player refresh support: HLS/DASH players
refetch the manifest from the original `/p/<token>` URL and segment
URLs are rewritten under the same token, so expiring the token
mid-match breaks playback on current Android (Media3), iOS (mpv) and
web (Shaka) players unless each player can swap to a refreshed
manifest URL without restarting. A refresh endpoint alone does not
help (any holder of a leaked token could refresh it), so it was not
added as dead code. Revisit when all three players support
manifest-URL refresh; then mint short-TTL sessions with an absolute
cap inside the encrypted session and refresh only up to that cap.

## 9. Remaining account-level decisions (not code)

- Cloudflare Rate Limiting/WAF rules or a Durable Object limiter for
  global (not per-isolate) limits (Backend-9); Vercel WAF (Backend-18).
- Per-IP installation-registration limiting / app attestation
  (Backend-2): PostgREST anon RPCs have no client IP in the DB; the
  10k/hour creation cap and registered-secret requirement are in code.

## Audit2 workflow/binary owner setup (Q2-03/Q2-05/Q2-24/T9)

Code is in the repo; these one-time settings cannot be committed.

### Release manifest signing key (T9)

```bash
openssl genpkey -algorithm ed25519 -out manifest-signing.pem
# Private key -> GitHub Actions secret NCA_MANIFEST_SIGNING_KEY (PEM contents)
NCA_MANIFEST_SIGNING_KEY="$(cat manifest-signing.pem)" \
  python3 scripts/sign_release_manifest.py --print-public-key
# Printed base64 public key -> Supabase Edge Function env
#   NCA_RELEASE_MANIFEST_PUBLIC_KEY
# Optional cert pin -> Supabase env NCA_EXPECTED_SIGNING_CERT_SHA256
#   (value: signing_cert_sha256 in the current feed latest.json)
```

Until both sides are set, publishes stay unsigned and the Telegram
caption stays softened; once set, the bot fails closed on a missing or
invalid manifest signature. Code-side status (#75):
`scripts/sign_release_manifest.py --status` reports configured / not
configured (exit 3 when absent, value never printed); after
provisioning, set `NCA_REQUIRE_MANIFEST_SIGNING=1` in the publish
workflows so a missing key fails the publish instead of silently
going unsigned again. `VIEWER_PUBLIC_API_KEY` absence is likewise a
503 `viewer_public_api_key_missing` from `viewer-network-api`, not a
client 401. Verified live 2026-12-21: `VIEWER_PUBLIC_API_KEY` was
set; `NCA_MANIFEST_SIGNING_KEY` provisioning is still owner-side and
was not verified from code. Rotate by generating a new keypair, updating
both stores, and publishing a fresh release so new `.sig` files land.

### Branch protection, environment, auto-merge (Q2-24/Q2-12)

1. Rulesets for `main` and `feed`: no force-push, no deletion.
2. Require the **All checks**, **Repo guards, syntax and hygiene** and
   **Security scanners** status checks on `main`
   (`scripts/apply_branch_protection.py --check/--apply`; re-checked
   2026-12-22, the repo-scoped token still gets 403, owner token needed).
3. Add a required reviewer to the `production-release` environment
   (publish-viewer-apk) and, if desired, `github-pages`.
4. Only after (2): set repository variable `DEPENDABOT_AUTOMERGE=true`
   to enable grouped patch auto-merge.
5. Create the `admin-web-only` and `perf` PR labels.

### Deploy surfaces and drift (Q2-05/Q2-10/Q2-29)

| Surface | Deploy path | Drift signal |
|---|---|---|
| Cloudflare public-api | CI workflow on merge | health smoke + Drift Check |
| GitHub Pages web | CI workflow on merge | post-deploy smoke + feed ci/web.json |
| Vercel web bundle | feed `web-release/latest.json` (source_commit/sha256) | Drift Check bundle presence |
| Vercel relay/web-entry | provider Git integration/manual | manual; no CI traffic (free plan) |
| Cloudflare viewer-proxy/network-backup | wrangler/manual per README | manual |
| Supabase Edge Functions | `supabase functions deploy` manual | manual; deno check in Security Scan |
| Feed branch | 7 writer workflows, retry/rebase loops | Drift Check status.json age |

Weekly: check Cloudflare KV write usage against the 1,000/day free
limit and Vercel usage; record both in the ops issue if trending up.
Rollback per surface: docs/ROLLBACK.md.

## Audit3 deploy order (B3-02/B3-03/B3-26)

1. B3-02 is closed by GitHub OIDC (no shared `FEED_SYNC_SECRET`): the
   sync workflow mints a short-lived OIDC token and
   `public-feed-lines` verifies it. Do not set a feed shared secret.
   Verify a no-header request gets 401 and the sync workflow succeeds.
2. Set Edge secret `VIEWER_PUBLIC_API_KEY` (current publishable key)
   before deploying `viewer-network-api` (hardcoded fallback removed).
3. Gateway rotation (B3-03): set `PLAYBACK_SESSION_SECRET`, deploy
   Worker, verify playback/ClearKey, seed read/write hashes, set
   `PLAYBACK_BACKEND_WRITE_SECRET`, replace `PLAYBACK_BACKEND_SECRET`
   with the read secret, verify lists/refresh, delete the legacy
   `cloudflare_playback` row. Confirm `LEGACY_CLEARKEY_INLINE` is unset.
4. Deploy Worker before Vercel relay (signed-relay v2; Worker accepts
   legacy signatures during rollout, Vercel sends v2 only).

## Improvements backend batch (2026-12-22 migration)

Deploy order: apply `20261222090000_imp_backend_controls_reports_health.sql`
first (health-scan fix, controls/reports RPCs, highlights gateway verify),
then Edge Functions (`stream-health`, `public-highlights`, `soco-links`,
`viewer-network-api`), then the Worker, then the Vercel relay. Before the
migration, `/app-config` fails open and `/reports` returns 502; highlights
details stay raw until both function and Worker deploy, so deploy those
two in the same window.

Verified live 2026-12-21 (names only, no values read):
`FEED_SYNC_SECRET` and `VIEWER_PUBLIC_API_KEY` were absent from Edge
secrets, and `private.gateway_secrets` held only the legacy
`cloudflare_playback` row. `VIEWER_PUBLIC_API_KEY` was then set to the
current publishable key (B3-26 done; it is a public key, not a secret).
Still blocked on a coordinated push/deploy window, in this order:

1. B3-02: closed by GitHub OIDC (see above); no secret to generate.
2. B3-03/#74: gateway rotation per §2, then delete the legacy
   `cloudflare_playback` row. Session dual-accept now ends by
   default once `PLAYBACK_SESSION_SECRET` is set (set
   `PLAYBACK_SESSION_LEGACY_DECRYPT=1` only as a 2h grace window
   during the rotation, then remove it). The legacy relay v1
   signature is likewise closed (`RELAY_LEGACY_SIGNATURE=1` is a
   rollback-only reopen). Optional: `PLAYBACK_BIND_IP=1` after
   confirming mint/playback networks match (B3-19 soft binding is on
   by default and now also shrinks budgets for unknown networks;
   hard binding fails closed on unknown IP and can break carrier-IP
   rotation mid-match).
3. B3-52: ClearKey license HEAD is closed; GET remains for iOS/web
   fetchers. Close GET only after both clients POST the license request.

Rate limiting (B3-18/23) now uses free Workers Rate Limiting bindings
(`RL_30/60/120/360/3000` in wrangler.toml, per-location) layered over
the per-isolate limiter; no paid WAF/DO is required. Soco cron is
`*/15` with volatile-change deferral (B3-07): worst case 96 KV puts/day
changed-every-run, ~32/day unchanged.

## Next backend batch (local, not yet deployed)

Deploy order: apply
`20261222130000_next_backend_health_attempts.sql` (channel-health
attempt caps; safe before or after the Edge Function), then Edge
Functions (`viewer-notify`, `stream-health`, `football-score-sync`,
`public-highlights`), then the Worker. No new secrets and no APK
change are required: notification content-dedupe reuses the existing
maintenance-lease RPC, and the FCM TTL/collapse/tag fields are
server-side only. Quiet hours are reported on audience preview
(`quiet_hours_yangon`) but not enforced server-side, because topic
broadcasts carry no per-device preference and night-match
announcements are legitimate; per-user quiet hours stay client-side.
After deploy, verify: audience preview count, one test-send, one
broadcast (a repeat of the same text within 10 minutes must return
409), Channel Health scan completes, Soco catalogue stays populated
across the hour, and highlights/source catalogues return ETag/304.

## Partial-backend batch (local, not yet deployed)

Deploy order: apply `20261222140000_partial_backend_gateway_legacy.sql`
(safe while only the legacy gateway row exists; it expires/deletes
nothing), then the Worker, then Edge Functions (admin/viewer bots).
No APK change and no new secrets. Notes:

- Playback network bind is now an HMAC (v2) with correct IPv6 /64 and
  IPv4-mapped handling; v1 session hashes are still accepted, so
  in-flight tokens (max 2h) do not mismatch. Soft by default as
  before; device binding remains impossible for old APKs (players
  send no installation header). Signed-relay IP verification is
  cached per request, fixing mint/playback via the relay falling
  back to the relay egress network.
- Gateway legacy: after seeding read/write rows and swapping Worker
  secrets (section 2), verify with `select * from
  public.gateway_secret_status();` (service role, no hashes), then
  `select public.set_gateway_legacy_deadline(now() + interval '1 day');`
  instead of deleting the legacy row by hand. It refuses until
  unexpired scoped rows exist. Set `PLAYBACK_SESSION_LEGACY_DECRYPT=0`
  in the same window.
- Soco KV: browser-budget charges flush every 30s of browser time
  instead of one put per attempt; HTTP-down/browser-up worst case is
  now ~96 snapshot puts + ~20 budget puts/day (was ~192).
- Telegram: probe waves widen to 24 for large catalogs (2400 lines
  rotate inside 30 minutes even if every line times out); reminder
  pulse sends 16-wide so a popular-match backlog drains in one pulse.

## Next-audit backend batch (B/B2, local, not yet deployed)

Deploy order: apply `20261222150000_next_backend_audit.sql` first
(it grants `submit_line_report` to anon/authenticated — the function
verifies the gateway write secret itself — and adds the health
fencing / auto-match / playback / lease-consume RPCs the functions
call with pre-migration fallbacks), then Edge Functions, then the
Workers (`public-api`, `viewer-proxy`, `network-backup`). No APK
change; no KV-write or Vercel increase. `wrangler.toml` gains exact-
tier rate-limit bindings `RL_90/RL_180/RL_900` (namespaces
1006/1007/1008); `RL_3000` is now unused and can be removed from the
dashboard later.

B-43 maintenance cron: the migration schedules
`nca-football-score-sync` (`*/5`) and `nca-auto-match-channels`
(`*/15`), but each job is a no-op until its Vault secret exists.
Since `20261223020000` a missing secret raises a WARNING naming the
seed step (visible in Postgres logs) instead of failing silently.
Seed once (values must match the Edge secrets):

```sql
select vault.create_secret('<SCORE_SYNC_CRON_SECRET value>',
  'nca_score_sync_cron', 'football-score-sync cron header');
select vault.create_secret('<64-hex auto-map pulse value>',
  'nca_auto_match_pulse', 'auto-match-channels pulse header');
```

The auto-match pulse value's SHA-256 must be the row in
`nca_epg_auto_sync_auth` (existing setup). After seeding, unschedule
any dashboard-created duplicates for these two functions; the
in-function leases prevent double maintenance meanwhile. Verify:
`select * from nca_private.maintenance_cron_status();` (both rows
`active` and `vault_secret_seeded` true; no secret values returned)
and one manual report from the app
(Admin line-report inbox shows it), one Channel Health scan, and
`/matches` freshness (`mirror_stale` absent when the feed is fresh).
