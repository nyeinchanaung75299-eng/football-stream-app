# Audit-2 remainders (APK batch) — status

**Historical (Q3-21):** this batch was merged/deployed in the Audit2
fix-all run (PRs #329/#332/#336, Viewer 9.8.37/Admin 2.5.55+, workflow/
font/icon files included). Kept for the fix rationale/audit trail; do
not read the status lines below as current state.
Hard constraints kept: no new Vercel traffic (several fixes reduce it),
no new Cloudflare KV writes, loading paths unchanged or faster, old-APK
compatibility preserved (legacy inline ClearKey and legacy installation
rows still work).

## Fixed in this batch
- Web: W-11 strict-hex inline keys + drop inline when license URL exists
  (close already cleared sources/cache); W-21 3g metered +
  online/offline/connection listeners; W-22 persisted Vercel route 30m,
  both Cloudflare aliases probed in parallel, `invalidate()` on network
  change; W-23 web provisional mirror at 0.7/1.2s, deleted/inactive
  mirror rows suppressed; W-24 embedded player unshipped (fixture only);
  W-56 single-gateway detector scan, explicit user retry.
- Telegram: T1 keyed/referer payloads never get a `t.me` URL (file only,
  warning + confirm); T34 setup copy live-push accurate, single token
  fetch; T35 Telegram identities centralised in
  `user_app/lib/telegram_links.dart` with validation + dart-define
  override; T10 backup secret scan hardened (token-shaped, fail closed).
  T9 caption already softened in the server-only run.
- Backend: B2-06 per-IP installation bucket (100/hr, carrier-NAT
  friendly) + activity secret enforcement for registered rows +
  `installation_cap_status()` for alerting (migration
  `20261221100000`); B2-14 `PLAYBACK_SESSION_TTL_SECONDS` clamp 30m-2h,
  default unchanged.
- Quality: Q2-21 dead screen deleted + `unused_dart_files` ratchet (0);
  Q2-20 silent catches 106->98 admin, https literals 56->50, ceilings
  lowered; Q2-18 shared package `packages/nca_shared` started
  (vpn_route + error_logging single copy, re-export shims).

## Partial / left, with reason
- Owner/paid/ops-secret (11): unchanged, see
  `docs/BACKEND_OPS_CHECKLIST.md` (B2-10/11/12/13/19 secret completion,
  B2-14 ClearKey pair rotation + true DRM, T24 project secret split,
  LICENSE, signing-key separation, paid WAF/DO/Browser-Run budgets).
- Workflow/binary (38): `.github/workflows/` and binaries untouched per
  instructions (Q2-01/02/03/04/05/06/07/09/10/11/13/14/15 wiring,
  W-44/45/48/49/50, T28, A-74 admin web icons, Myanmar font binaries).
- Q2-18 giant files / full shared package / typed models: incremental
  per-touch only; ceilings ratcheted, not yet lowered for giant files.
- Q2-08/17/19/22/31/34 remainders are CI-workflow wiring; guard scripts
  and Makefile targets exist from the server-only run.
- A-78 `--no-fatal-infos`: needs a Flutter SDK run to count/fix infos;
  not available in this environment.
- T35 remote-config bot username: no config endpoint exists; adding one
  would add a loading-path fetch. Centralised + validated instead.
- B2-06 full closure needs Play Integrity/app attestation (APK + ops);
  direct `note_viewer_installation` last-seen spoof for registered rows
  remains (activity/version path is now secret-gated).
- B2-14 shorter TTL default needs player manifest-refresh verification
  on real devices before lowering below 2h.

## Release push remainder (2026-12-21, Viewer 9.8.37 / Admin 2.5.55)
- The GitHub snapshot connector carries UTF-8 text only: 251 of 286
  changed files vs `main` push through it. Held back (35): 23
  `.github/workflows/*.yml`, 11 binary files (app/web icons, Myanmar
  `.ttf` fonts), and 1 deletion
  (`admin_app/lib/screens/match_channel_lines_page.dart`, unreferenced;
  stays on GitHub until the patch lands).
- Held-back set ships as `audit2-workflow-binary.patch` for a
  user/Codex push. Until it lands: CI runs the previous workflows,
  icons stay at their previous artwork, and the Myanmar font
  declaration in `user_app/pubspec.yaml` stays commented out (declaring
  missing `.ttf` assets fails flutter test/build); uncomment it in the
  same commit that lands the font binaries.
- Owner items (secret rotation, MIT LICENSE) were completed by the
  owner outside this branch; LICENSE is in this change set.
- CI correction (PR #332): customer export now carries
  `packages/nca_shared` (path dependency of both apps), and the Viewer
  native restore position uses the Media3 1.4.1
  `setMediaItem(item, startPositionMs)` overload instead of the
  non-existent `MediaItem.Builder.setStartPositionMs`.
