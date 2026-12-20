# Audit2 owner-decision items — decisions taken (2026-12-21)

The 11 owner/paid/ops-secret items from the second exhaustive audit
(`football-stream-app-audit2-316.md`) were decided with sensible
defaults approved by the owner on 2026-12-21. Standing constraints for
every decision: **no paid spend**, Vercel stays the gated free-plan
fallback (no usage increase), no extra Cloudflare KV writes, loading
speed first, compact UI layouts stay, and no secret rotation that
breaks old APKs. Secret **values** are never recorded here — names
only.

Status key: **done** = code and/or live change complete and verified;
**documented** = decision recorded, no code change wanted;
**partial/blocked** = exact remaining step named.

## V29 — 8-item single-row bottom nav — done (keep, documented)

Decision: keep the compact single-row nav (the two-row nav was already
tried and reverted per user dislike #1). Accepted trade-off: tap width
is screenWidth/8, i.e. below the 48dp guideline under 384dp width.
Mitigations landed in `user_app/lib/widgets/premium_bottom_nav.dart`:
short visible labels stay, the abbreviated `HL` now has the full
semantic name "Highlights" (Burmese: အထူးအသားပေးများ) for screen
readers in both the bottom nav and the wide-layout rail, and the nav
height grows with the system text scale (64dp → up to ~86dp) instead
of shrinking labels further. APK-batch item (next Viewer update).

## A-94 — Admin dashboard Counts card — documented (do not re-add)

Decision: the dashboard counts/summary card stays removed (user
dislike #5). Verified absent from
`admin_app/lib/screens/dashboard_page.dart`. Do not re-add it in
future batches; device/installation counts remain available through
the existing Admin surfaces and are active-installation counts, not
people. No code change.

## T10 — Source-backup zip on public feed — partial (private by default)

Decision: the source backup is **private**.
Landed in code:

- `scripts/project_backup.py` now fails closed on a secret scan:
  expanded deny-list (`.env*`, `google-services.json`, `*.key`,
  `*.p8`, `*.token`, credentials/service-account files, keystores,
  private keys) plus high-confidence content patterns (private-key
  headers, AWS/GitHub/Telegram/Supabase-secret/Slack tokens, Google
  API keys, JWTs). Publishable client keys are not secrets; the one
  Firebase client API key in
  `admin_app/lib/services/admin_identity.dart` is narrowly
  allowlisted. The scan passes on the real repo.
- `scripts/verify_project_backup.py` runs the same scan on archive
  contents, and the publish workflow
  (`.github/workflows/project-source-backup.yml`) now verifies the
  archive before publishing.
- The Admin bot (`telegram_project_backup.mjs`) reads the backup
  **first** from authenticated Supabase Storage (private bucket
  `project-backups`, service-role only) and only falls back to the
  legacy public feed copy while private storage is unseeded.
  `PROJECT_BACKUP_PRIVATE_ONLY=1` disables the fallback.
- The workflow publishes **only** to private storage when the
  `SUPABASE_URL` + `SUPABASE_SERVICE_ROLE_KEY` GitHub secrets are
  configured; otherwise it keeps the legacy feed publish with a
  warning so `/backup_source` keeps working.

Live: the private `project-backups` bucket was created
(`public=false`, 45MB limit).

Remaining (owner/Codex, because Muse cannot set GitHub secrets or
push workflow files): add the two GitHub secrets above, push the
workflow change, run the workflow once, verify `/backup_source`
delivers from private storage, then delete
`feed/public/project-backup/` from the feed branch and set the Edge
secret `PROJECT_BACKUP_PRIVATE_ONLY=1`. Until then the old public zip
remains downloadable — it passed the secret scan, but treat the
migration as unfinished.

## T24 — Project-wide Supabase secrets / project split — done (keep single project)

Decision: keep **one** Supabase project. Splitting viewer/admin bots
into separate projects would duplicate the database, migrations,
cron, storage and free-tier operations for a solo owner, and the bots
share the same data. Revisit if: a second maintainer/team appears,
the viewer bot needs a materially different trust level, Supabase
ships per-function secret scoping (adopt it then), or any bot-secret
leak is suspected (rotate first, split second).

Interim hardening landed: each Telegram function now receives only an
allowlisted env subset (`supabase/functions/_shared/env_allowlist.mjs`)
— the viewer handler's env no longer contains the admin bot token or
admin user IDs, the admin handler's env excludes the viewer token,
and telegram-connect (which legitimately registers both bots) gets an
exact list. Honest limit: Edge secrets are still project-wide in the
isolate, so this is defence in depth against bugs/log leaks, not
isolation against arbitrary code execution. Never log env.

## B2-10 — Public feed secret (`FEED_SYNC_SECRET`) — blocked on GitHub secret

Live check 2026-12-21: `FEED_SYNC_SECRET` is set in neither GitHub
Actions nor the Edge Function, so `public-feed-lines` is
throttled/cached but unauthenticated. Code already supports it.
Setting the function secret first would break the sync workflow
(401), and Muse's GitHub token cannot set Actions secrets
(403, Actions-read-only). Remaining owner step, in order:

1. Generate a ≥32-byte random secret; add it as the GitHub Actions
   secret `FEED_SYNC_SECRET`.
2. Set the same value as the Supabase Edge secret `FEED_SYNC_SECRET`.
3. Verify: request without `x-feed-sync-secret` returns 401, the
   sync workflow still succeeds.

## B2-11 — Legacy gateway secret + playback-key coupling — partial

Live check: `private.gateway_secrets` still holds only the legacy
`cloudflare_playback` row (no scope/key_id); the Worker holds only
`PLAYBACK_BACKEND_SECRET`. Rotating the gateway secret now would
invalidate in-flight playback/ClearKey sessions (they are encrypted
with it), so it was **not** rotated live.

Landed in code (`cloudflare/public-api/src/index.js`):
`PLAYBACK_SESSION_SECRET` separates session encryption from the
gateway secret, with dual-decrypt (dedicated → legacy gateway →
`PLAYBACK_SESSION_SECRET_OLD`) so existing sessions keep working.
Safe sequence after this code deploys:

1. Set Worker secret `PLAYBACK_SESSION_SECRET` (new random value);
   verify playback and ClearKey lines.
2. Seed `cloudflare_playback_read`/`cloudflare_playback_write`
   hashes (checklist §2), set `PLAYBACK_BACKEND_WRITE_SECRET`, then
   replace `PLAYBACK_BACKEND_SECRET` with the read secret; verify
   match/channel/Live2/combat lists and imported-source refresh.
3. Delete the legacy `cloudflare_playback` row to end dual-accept.
4. Assert scoped acceptance in tests (read secret rejected by write
   RPCs and vice versa) before deleting the legacy row.

## B2-12 — Shared cron secret fallback — done (live)

Live 2026-12-21: generated and set `SCORE_SYNC_CRON_SECRET` and
`STREAM_HEALTH_CRON_SECRET` as Edge secrets, repointed the
`football-score-sync` pg_cron job header to the new per-function
secret, verified the function returns 200 with the new secret and
401 with a wrong one, then deleted the shared `CRON_SECRET`. The
stream-health cron path already used its pulse key, so its
per-function secret is defence in depth for direct calls. Values
exist only in the Supabase secret store / cron job; rotate by
repeating the same sequence. (During inspection the old shared
value was briefly visible in a tool output; it is now deleted and
useless.)

## B2-13 — Monitor/FCM encryption keys — done (live)

Live 2026-12-21: generated and set `MONITOR_ENCRYPTION_KEY` (new
monitor writes become v2; the three existing v1 provider rows —
cloudflare, posthog, vercel — re-encrypt on next read; v1 fallback
retained). Seeded Vault secret `nca_fcm_token_key` and ran
`encrypt_viewer_fcm_tokens()`: 3 tokens encrypted, 0 plaintext
remaining (94 installation rows total). New token writes encrypt
automatically. Keep both keys stable; rotation notes are in
`docs/BACKEND_OPS_CHECKLIST.md` §4–5. Retention cron jobs
(`nca-telegram-retention`, `nca-viewer-retention`,
`nca-viewer-tools-retention`) verified present and active.

## B2-19 — Per-isolate limiter / playback budget — done (free alternative)

Decision: **no paid WAF/Durable Object**. The free alternative
landed:

- `claimPlaybackBudget` records a client IP only after a successful
  claim, so rejected IPs can no longer pollute a session's
  distinct-IP budget and block the legitimate viewer; the budget map
  is hard-capped with expiry + oldest-first eviction. The soft rate
  limiter already had equivalent caps. No KV writes added.
- Relay signing completed live 2026-12-21: `RELAY_SIGNING_SECRET`
  set on the Vercel relay project (`nca25-live-relay`, production,
  sensitive) and the relay redeployed, then the same value set as a
  Cloudflare Worker secret on `football-public-api`. Signed relay
  traffic now gets per-client-IP buckets; unsigned relay claims get
  the direct per-IP limit (spoofing the relay UA gains nothing).
  Rollback: delete the Worker secret to restore the shared bucket.
- Accepted residual: per-isolate limits still multiply across
  isolates. That is the free-plan trade-off; revisit only if abuse
  is observed, and prefer Cloudflare free-tier rate-limiting rules
  before any paid add-on.

## Q2-24 — Feed branch protection — blocked on owner settings

Live check 2026-12-21: the repository has **no rulesets**
(`GET /repos/.../rulesets` returned `[]`); classic branch protection
could not be read or set with Muse's token (403, Actions-read-only),
and the GitHub MCP connector exposes no branch-protection tool.
`CODEOWNERS` assigns everything to the solo owner, so required
review would deadlock self-merged PRs. Owner steps (GitHub →
Settings → Rules → Rulesets, ~5 minutes):

1. Ruleset for `main` and `feed`: block force pushes, block
   deletions. (This alone closes the fat-finger/compromised-token
   rewrite risk for the updater channel.)
2. For `main` only: require status checks (the Verify Apps
   aggregator) before merging; do **not** require approving reviews
   while solo (self-review does not count), or add a second
   maintainer first.
3. Keep an owner bypass for emergencies and document its use in the
   release notes; snapshot feed manifest hashes in release tags.

Until step 1 is done, one compromised workflow token can still
rewrite the feed branch. This is the highest-value remaining owner
action in this list.

## Q2-32 — LICENSE — done (MIT)

Decision: **MIT License**, copyright holder recorded as the
repository account `nyeinchanaung75299-eng` (no personal name
invented). `LICENSE` added; `CONTRIBUTING.md` updated. Customer
builds carry MIT terms for the source; signing keys, credentials,
customer profiles and operational data are not part of the licensed
source. If the owner later wants proprietary customer terms, that is
a separate commercial agreement on top of MIT, not a repo change.

## Live changes made 2026-12-21 (names only)

- Supabase Edge secrets set: `MONITOR_ENCRYPTION_KEY`,
  `SCORE_SYNC_CRON_SECRET`, `STREAM_HEALTH_CRON_SECRET`.
- Supabase Edge secret deleted: `CRON_SECRET` (shared fallback).
- pg_cron job `football-score-sync` header repointed to the
  per-function secret.
- Supabase Vault secret created: `nca_fcm_token_key`;
  `encrypt_viewer_fcm_tokens()` encrypted 3 rows.
- Supabase Storage bucket created: `project-backups` (private).
- Vercel env set: `RELAY_SIGNING_SECRET` on `nca25-live-relay`
  (production); relay redeployed to production.
- Cloudflare Worker secret set: `RELAY_SIGNING_SECRET` on
  `football-public-api`.
- No paid resources created; no Vercel usage increase (one redeploy
  of the existing relay); no KV writes added; no APK published.
