# Remaining web/backend partials — remain-web-backend (local, not pushed)

> **Archived (2026-12-22) (Q-19):** historical branch notes, merged to main and shipped in later releases; do not read "local only / no push" below as current state.


Base `origin/main` d8023b1. Audit first: several items were already
partly done in earlier batches (one merged CSS layer, `player.js`
deferred, soft network bind, empty-IP shared bucket, per-response
media byte cap, ClearKey inline default-off). This branch tightens
what code can tighten without breaking old APKs, the Vercel free
plan, or the Cloudflare KV budget (no new KV writes, no new Vercel
routes/invocations; public routes still Cloudflare-first).

## Done (code + tests)

- **#10 Web player CSS/JS** — three layers now: critical shell CSS
  inline in `user_app/web/index.html` (58.5KB → 12.9KB), player CSS
  in `user_app/web/player.css` loaded non-render-blocking
  (preload + onload swap, `<noscript>` fallback, overlay hidden by
  the critical layer until it arrives), analytics + PWA/banner in
  deferred `user_app/web/shell.js`. `player.js` was already
  deferred. The tiny startup script stays inline on purpose: it
  defines `ncaAppBoot.fail` before the async bootstrap can error.
  Stamp script versions `player.css`/`shell.js`; size budget counts
  them; embedded-player fixture inlines `player.css` as before.
  Needs a web build + live check before claiming visual parity.
- **#40 Legacy ClearKey inline** — closed in code.
  `LEGACY_CLEARKEY_INLINE` no longer does anything; `key_data` is
  always null in list responses. Old APKs lose ClearKey lines only.
- **#74 Gateway/legacy dual-accept (code side)** — session
  dual-decrypt ends by default once `PLAYBACK_SESSION_SECRET` is
  set (`PLAYBACK_SESSION_LEGACY_DECRYPT=1` is now an explicit 2h
  grace opt-in, was opt-out); legacy relay v1 signature closed
  (`RELAY_LEGACY_SIGNATURE=1` rollback-only; relay sends v2 only).
  Signed-relay verification is memoized per request (the single-use
  nonce previously made the 2nd/3rd in-request checks fail) and the
  nonce is recorded only after HMAC verification. Bad-token
  negative cache keys on the decrypt-secret generation so rotation
  is not poisoned by earlier 410s.
- **#76 Relay limiter (free alternative)** — aggregate `/p/` byte
  budget 192MB/min per token+IP (pre-fetch 429 once exhausted,
  `RELAY_MEDIA_BYTES_PER_MINUTE` tunable), empty-IP credentialed
  buckets x2 instead of public x8 (empty-IP was already bounded,
  not fail-open), per-response 128MB cap unchanged. Forwarded
  public routes already get the Worker's free per-location Rate
  Limiting bindings.
- **#75 Ops secrets (code side only, no values)** — missing
  `VIEWER_PUBLIC_API_KEY` is a 503 `viewer_public_api_key_missing`
  (was a misleading client 401); `sign_release_manifest.py
  --status` reports configured/not (exit 3 absent) and
  `NCA_REQUIRE_MANIFEST_SIGNING=1` / `--require` fails closed once
  the owner provisions the key.

## Partial (tightened, remainder needs ops/owner/device)

- **#20 Playback token bind** — network bind tightened: IPv6 /64
  now expands `::` (same network in different spellings previously
  hashed differently), IPv4-mapped IPv6 binds as IPv4 /24, unknown
  current network shrinks soft budgets and fails closed under the
  opt-in hard bind (`PLAYBACK_BIND_IP=1`). Device binding remains
  partial: Media3/Shaka/mpv segment requests cannot all carry an
  installation header yet, and hard IP binding by default would
  break Myanmar carrier-IP rotation — both need player work +
  production network-match evidence, not a server flag flip.
- **#39 Duplicate lib / Cola/Fawa / iOS host** — shared endpoint
  table (incl. Vercel/iOS hosts), `publicApiHeaders`,
  `independentImageUrl`, and Cola/Fawa display names moved to
  `packages/nca_shared/lib/network_endpoints.dart`; both apps
  re-export it, app-specific endpoints stay per app. Diverged
  same-basename count stays 14 (ratchet ceiling): the remaining
  files are genuinely diverged app variants (theme, installer,
  football_english, resilient_logo, …), not literal copies.
  No Flutter/Dart toolchain in this environment, so Dart changes
  are syntax-reviewed + ratchet-checked only, not analyzed/tested.
- **#74 Gateway rotation (ops side)** — deleting the legacy
  `cloudflare_playback` DB row and setting the dedicated/write
  secrets are production ops steps (§2 of BACKEND_OPS_CHECKLIST);
  code cannot end that dual-accept safely without knowing rotation
  happened. Write-secret fallback to the read/legacy secret stays
  for the same reason.
- **#76 Shared limiter** — truly shared (cross-isolate) limiting
  still needs Vercel WAF or an external KV account (owner/paid).
  Per-isolate limits multiply across isolates on the free plan.
- **#75 Secret provisioning** — `VIEWER_PUBLIC_API_KEY` was set
  live 2026-12-21 (recorded in BACKEND_OPS_CHECKLIST);
  `NCA_MANIFEST_SIGNING_KEY` + public-key counterpart remain
  owner provisioning, not verifiable from code.

## Blocked

- None newly blocked. Web visual parity (#10) and Dart analyze/test
  (#39) need a build/device/CI run outside this local scope.
