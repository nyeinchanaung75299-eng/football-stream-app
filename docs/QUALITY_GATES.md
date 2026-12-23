# Quality gates

What runs on every PR, and the deliberate ratchets behind it.
`scripts/check_workflow_gates.py` (Q2-01 meta-guard) fails CI if a gate
named here is not referenced by a workflow, so this table cannot drift
into fiction again.

| Gate | Where | Blocking? |
|---|---|---|
| `flutter analyze` with `analysis_options.yaml` (flutter_lints) | Verify Apps, Build Android APKs, Deploy Web | Yes for warnings/errors; `--no-fatal-infos` until the info ratchet reaches zero (below) |
| Analyzer info ratchet (`scripts/check_analyzer_infos.py`) | Verify Apps | **Blocking since 2026-12-21 (Q3-4)**; a null ceiling (Admin) prints the measured count and passes until set from that CI output, a set ceiling (Viewer 52) fails on growth; at zero, drop `--no-fatal-infos` (V45/A-78/Q2-16) |
| `dart format --set-exit-if-changed` | Verify Apps | Non-blocking until the one-time repo-wide `dart format` commit lands, then remove `continue-on-error` |
| `flutter test --coverage` + coverage floor | Verify Apps | Yes; floors 46% per app / 20% nca_shared (`scripts/coverage_floors.json`), committed minimums enforced in `check_coverage_floor.py` so the JSON cannot be lowered quietly (Q3-16); fail-closed on missing lcov including the admin segfault fallback, which re-runs **with** coverage (Q2-08) |
| Node/Python suites + test-wiring guard | Verify Apps quality-guards job | Yes; every `scripts/test_*.mjs` must be workflow-referenced |
| Ratchet guard | Verify Apps (`make quality-guards`) | Yes; silent catches, source-text asserts, https literals, >800-line Dart files may only shrink |
| Docs/fakes-parity/live-network/localisation/workflow meta-guards | Verify Apps (`make quality-guards`) | Yes |
| Size budgets (`scripts/check_size_budgets.py`) | Verify Apps (assets), Build Android APKs (APKs), Deploy Web (bundle) | Yes at generous first ceilings in `scripts/size_budgets.json`; tighten from CI-printed sizes |
| Release identity gate (`scripts/check_release_notes.py`) | Build Android APKs + Publish signed Viewer APK publish paths | Yes; pubspec version needs a CHANGELOG entry, notes non-empty (Q2-35) |
| Generated-platform verification (`scripts/verify_generated_platform.py`) | Verify Apps, Build Android APKs | Yes; manifest permissions/exported flags/label/icon asserted, snapshot artifact uploaded (V46) |
| Secret/hygiene guard + token patterns | Security Scan guards job | Yes |
| Node/Python/shell syntax checks | Security Scan | Yes |
| gitleaks, ShellCheck, ruff E9/F | Security Scan | **Yes** since Q3-4 triage 2026-12-21 (gitleaks allowlist = public client keys/cache keys/named test fixtures only; full ruff backlog ratcheted in `scripts/ruff_baseline.json`) |
| CodeQL, full ruff + format, `deno check`, ktlint | Security Scan | **Non-blocking until 2027-01-31** (Q3-4 deadline): triage findings, then remove `continue-on-error` per tool; after the deadline this row must not still say non-blocking. All actions SHA-pinned (Q3-13), ktlint checksum-verified, scanner tools cached |
| Deploy workflows on PR | Build Android APKs (workflow/script changes), Deploy Web, Deploy Cloudflare | Build/verify only; publish/deploy steps require `main` + push/dispatch |
| Aggregator check | Verify Apps `all-checks` job | Required status check #1 (below) |
| Benchmark | Compare Web startup workflow | `perf` label / manual only (weekly removed Q3-14); interleaved samples, fails on >25% P50 regression (Q2-13) |
| Drift/staleness | Drift Check workflow (daily) | Fails + opens an issue when feed sync/CI status/Pages go stale (Q2-05/Q2-29); the Worker publishes `BUILD_SHA` in `/health` (stamped by the deploy workflow) and drift runs `--require-sha`, so missing/mismatched deployed SHA fails unless the surface is unchanged since deploy (Q3-8) |

## CI shape (Q2-06/Q2-14)

- Verify Apps always runs quality-guards; Admin/Viewer jobs run only
  when their surface changed (changes job). The `admin-web-only` PR
  **label** (not title text) skips Viewer/APK work.
- Publish tokens must **start** the commit subject:
  `[publish-update] …` / `[publish-admin-only] …`, or use workflow
  dispatch. Quoted tokens in merge/revert bodies no longer publish.
- Workflow/artifact names are version-free (`Build Android APKs`,
  `NCA-Viewer-Release-APKs`, `NCA-Admin-Release-APKs`, `NCA-Web`);
  published versions are tagged `viewer-v<version>`/`admin-v<version>`.
- Runners pinned (`ubuntu-24.04`, `macos-15` + Xcode 26.3 for iOS —
  keep that pairing with Flutter 3.50.3), actions SHA-pinned (meta-guard fails on tag pins, Q3-13), timeouts/retention on every
  job/artifact, `persist-credentials: false` on read-only checkouts.
- Signing key is decoded only after `pub get`/analyze/test in the
  build job (Q2-03). Since 2026-12-21 (Q3-9) publish is its own job:
  build holds signing secrets with a read-only token, publish holds
  the write token and downloads the signed APK artifacts, never
  seeing signing secrets. Separating Admin/Viewer keys remains a
  follow-up at key rotation. `publish-viewer-apk` runs in the
  `production-release` environment — add a required reviewer there.
- Dependabot groups minor/patch per ecosystem (Q2-12). Patch
  auto-merge is prepared but disabled until the owner sets
  `DEPENDABOT_AUTOMERGE=true` **after** required checks exist.

## Dependency policy (Quality-18/19)

- Caret ranges + committed lockfiles are the default. Exact pins are for
  packages whose upstream has broken us or is pre-release.
- `flutter_inappwebview` is pinned exact at `6.2.0-beta.3`. Checked
  pub.dev 2026-12-21 (Q3-19), re-checked 2026-12-22: latest stable
  is still 6.1.5 (older line, no
  6.2 stable yet); the settings fields/JS handlers used exist in 6.1,
  so 6.1.5 is a downgrade candidate, but it must pass an on-device
  detector + Pop-up Restricted Player test before switching — do not
  float on `^...-beta`. Re-check at every Flutter pin bump.
- Direct dependencies shared by both apps should declare the same
  constraint in both pubspecs; regenerate both lockfiles in the same PR.

## Test standards (Q2-17/Q2-19/Q2-22/Q2-36)

- **No live network in tests.** Stub `globalThis.fetch`; live checks are
  labelled non-blocking `diagnose_*.mjs` smokes with timeouts.
- **Source-text asserts are ratcheted, behaviour asserts are not.**
- **Mocking standard: hand-written fakes**, byte-identical copies in both apps; `packages/nca_shared` now exists
  (error_logging + vpn_route, own lint/test) and fakes move there next.
- **Local parity:** `make quality-guards` is what CI runs.
- **Myanmar rendering:** Noto Sans Myanmar is bundled in Viewer and
  Admin (OFL, `*/assets/fonts/`, Q3-33); `check_localisation.py`
  guards it and both apps have `test/myanmar_font_test.dart` (Admin
  also checks overflow at 1.3x text scale). Pixel goldens still need
  a Flutter-generated baseline.
- **Kotlin:** native player compiles in PR verify with the same
  configure script as release; ktlint runs non-blocking in Security
  Scan until triaged.

## Deferred, with owners' next step

- **Deadline 2027-01-31 (Q3-4):** set the Admin analyzer-info ceiling
  from the CI count the blocking ratchet now prints, land the format
  commit, make format/CodeQL/deno/ktlint blocking after triage
  (gitleaks/ShellCheck/ruff-E9F/analyzer ratchet already block).
  Until then they are non-blocking and must be described so.
- Required branch-protection checks (Q3-3, owner to enable): run
  `python3 scripts/apply_branch_protection.py` for the exact payload
  (required contexts `All checks` + `Repo guards, syntax and
  hygiene` + `Security scanners`, no force-push/delete; path-scoped
  workflows are not required or PRs that never trigger them would
  block forever). The meta-guard asserts every context is a real job
  name and ratchets `continue-on-error` steps at the 2026-12-22 count
  (9). Attempted via API 2026-12-21 and re-checked 2026-12-22: the
  repo-scoped token lacks Administration permission (403 on GET and
  PUT), so applying needs an owner token
  (`GH_TOKEN=... python3 scripts/apply_branch_protection.py --check` / `--apply`)
  or Settings -> Branches. Until then `all-checks` does not block
  merges by itself.
- Branch protection/rulesets + required `all-checks`, environment
  reviewer, manifest-signing key, LICENSE: owner decisions
  (docs/BACKEND_OPS_CHECKLIST.md).
- Separate Admin/Viewer signing keys at rotation; check in platform
  trees long-term (Q2-11).
- iOS distribution is **de-scoped** until the owner decides otherwise:
  simulator compile only, no codesign/TestFlight path (Q2-11).
- Convert source-text tests to behaviour tests opportunistically.
- Quality batch 2026-12-21: duplicate lib 17->14 (myanmar_time,
  apk_action, theme_controller in nca_shared), empty Dart catches
  converted to `logCaughtError` (ceilings lowered), versionCode
  formula single-sourced in `scripts/version_code.py` (Q3-36),
  inline workflow Python ratcheted at 8 (Q3-28), job timeout ceiling
  45m in the meta-guard (Q3-30), debug APKs arm64-only like release
  (no unused ABI builds), benchmark baseline must be a strict
  ancestor of HEAD (Q3-14), admin segfault retry is serial with
  last-test diagnostics (Q3-15), backup still public until the owner
  sets the private-storage secrets + `PROJECT_BACKUP_PRIVATE_ONLY=1`
  (Q3-27, workflow summary says so on every run).

## Next-audit quality batch (2026-12-22, Q/Q2)

- **Drift surfaces (Q-1):** checked with deployed SHA — Cloudflare
  public-api only. viewer-proxy, network-backup and altare-channels
  now serve `/health` with `sha: env.BUILD_SHA` in code (2026-12-23),
  but they deploy outside CI: the owner must redeploy each with
  `--var BUILD_SHA:<sha>` before drift-check can require it (adding
  them now would fail daily on the unstamped live Workers). Supabase
  Edge Functions and Vercel relay/web-entry still have no SHA endpoint
  (Vercel is not polled: free plan); the daily run summary lists this.

- **Signing keys (Q-2):** workflows now prefer per-app secrets
  (`NCA_ADMIN_*` / `NCA_VIEWER_*`) and fall back to the legacy shared
  `NCA_*` set. Separation completes only when the owner provisions
  distinct keystores at rotation; until then one leak still hits both.
- **Source backup (Q-12): STILL PUBLIC** until the owner configures
  private Supabase storage secrets, verifies one private publish, and
  sets `PROJECT_BACKUP_PRIVATE_ONLY=1`; the workflow summary warns on
  every public publish.
- **Ratchet targets (Q-11):** silent_catch_web 67 -> 0 by logging in
  player.js/shell.js best-effort catches; dart_source_text_asserts
  186 and source_text_asserts 96 shrink as behaviour tests replace
  them; https_literals_js 90 / https_literals_outside_endpoints 43
  shrink into endpoint tables. Ceilings may not rise in a PR
  (check_ratchet_base.py vs PR base, Q2-7).
- **Admin tester segfault (Q-9):** chunked coverage runner remains
  (root cause not isolated; last checked 2026-12-22). Diagnostics name
  the last-started test per crash; remove chunking only after a CI run
  proves the full suite stable unchunked.
- **Tool pins (Q-20/Q2-21):** deno 2.1.4, ruff 0.8.4, ktlint 1.3.1,
  Flutter 3.50.3, Node 24.22.3 are workflow pins Dependabot cannot
  see; re-check quarterly. No Gradle/Docker files are checked in
  (platform trees are generated), so gradle/docker Dependabot
  ecosystems have nothing to scan until trees are checked in.
- **Gradle locking (Q2-6):** `flutter pub get --enforce-lockfile`
  everywhere; Gradle dependency locking needs committed lockfiles in
  checked-in platform trees, so it waits for that (Q2-11).
- Inline workflow Python ceiling is 0 (Q-13, all heredocs extracted to scripts/ with tests 2026-12-23); artifact retention
  ceiling 14 days (Q-22); coverage floors 47/47 (Q-8).
