# Quality gates

What runs on every PR, and the deliberate ratchets behind it.
`scripts/check_workflow_gates.py` (Q2-01 meta-guard) fails CI if a gate
named here is not referenced by a workflow, so this table cannot drift
into fiction again.

| Gate | Where | Blocking? |
|---|---|---|
| `flutter analyze` with `analysis_options.yaml` (flutter_lints) | Verify Apps, Build Android APKs, Deploy Web | Yes for warnings/errors; `--no-fatal-infos` until the info ratchet reaches zero (below) |
| Analyzer info ratchet (`scripts/check_analyzer_infos.py`) | Verify Apps | Non-blocking until the first CI run sets ceilings in `scripts/analyzer_info_baseline.json`, then blocking and only shrinking; at zero, drop `--no-fatal-infos` (V45/A-78/Q2-16) |
| `dart format --set-exit-if-changed` | Verify Apps | Non-blocking until the one-time repo-wide `dart format` commit lands, then remove `continue-on-error` |
| `flutter test --coverage` + coverage floor | Verify Apps | Yes; floors 44% per app (`scripts/coverage_floors.json`), fail-closed on missing lcov including the admin segfault fallback, which re-runs **with** coverage (Q2-08) |
| Node/Python suites + test-wiring guard | Verify Apps quality-guards job | Yes; every `scripts/test_*.mjs` must be workflow-referenced |
| Ratchet guard | Verify Apps (`make quality-guards`) | Yes; silent catches, source-text asserts, https literals, >800-line Dart files may only shrink |
| Docs/fakes-parity/live-network/localisation/workflow meta-guards | Verify Apps (`make quality-guards`) | Yes |
| Size budgets (`scripts/check_size_budgets.py`) | Verify Apps (assets), Build Android APKs (APKs), Deploy Web (bundle) | Yes at generous first ceilings in `scripts/size_budgets.json`; tighten from CI-printed sizes |
| Release identity gate (`scripts/check_release_notes.py`) | Build Android APKs + Publish signed Viewer APK publish paths | Yes; pubspec version needs a CHANGELOG entry, notes non-empty (Q2-35) |
| Generated-platform verification (`scripts/verify_generated_platform.py`) | Verify Apps, Build Android APKs | Yes; manifest permissions/exported flags/label/icon asserted, snapshot artifact uploaded (V46) |
| Secret/hygiene guard + token patterns | Security Scan, Verify Release Source Hygiene | Yes |
| Node/Python/shell syntax checks | Security Scan | Yes |
| gitleaks, CodeQL, shellcheck, ruff, `deno check`, ktlint | Security Scan | Non-blocking triage first; remove `continue-on-error` per tool after first findings are fixed (Q2-07/Q2-25). New actions are version-tagged; SHA-pin at the first Dependabot PR |
| Deploy workflows on PR | Build Android APKs (workflow/script changes), Deploy Web, Deploy Cloudflare | Build/verify only; publish/deploy steps require `main` + push/dispatch |
| Aggregator check | Verify Apps `all-checks` job | The single required status check to enable in branch protection (owner, Q2-24) |
| Benchmark | Compare Web startup workflow | `perf` label / weekly / manual only; interleaved samples, fails on >25% P50 regression (Q2-13) |
| Drift/staleness | Drift Check workflow (daily) | Fails + opens an issue when feed sync/CI status/Pages go stale (Q2-05/Q2-29) |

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
  keep that pairing with Flutter 3.50.3), actions SHA-pinned except
  newly added ones awaiting Dependabot, timeouts/retention on every
  job/artifact, `persist-credentials: false` on read-only checkouts.
- Signing key is decoded only after `pub get`/analyze/test in the
  build job (Q2-03). Residual: publish steps share that job's write
  token; splitting publish into its own job and separating Admin/Viewer
  keys remain follow-ups at key rotation. `publish-viewer-apk` runs in
  the `production-release` environment — add a required reviewer there.
- Dependabot groups minor/patch per ecosystem (Q2-12). Patch
  auto-merge is prepared but disabled until the owner sets
  `DEPENDABOT_AUTOMERGE=true` **after** required checks exist.

## Dependency policy (Quality-18/19)

- Caret ranges + committed lockfiles are the default. Exact pins are for
  packages whose upstream has broken us or is pre-release.
- `flutter_inappwebview` is pinned exact at `6.2.0-beta.3`: the admin
  detector depends on beta APIs (`InAppWebViewSettings`, JS handlers).
  Move to the first stable 6.x that compiles against Flutter 3.50.3 and
  passes the detector tests; do not float on `^...-beta`. Review date:
  re-check at every Flutter pin bump.
- Direct dependencies shared by both apps should declare the same
  constraint in both pubspecs; regenerate both lockfiles in the same PR.

## Test standards (Q2-17/Q2-19/Q2-22/Q2-36)

- **No live network in tests.** Stub `globalThis.fetch`; live checks are
  labelled non-blocking `diagnose_*.mjs` smokes with timeouts.
- **Source-text asserts are ratcheted, behaviour asserts are not.**
- **Mocking standard: hand-written fakes**, byte-identical copies in
  both apps until a shared package exists.
- **Local parity:** `make quality-guards` is what CI runs.
- **Myanmar rendering:** Noto Sans Myanmar is bundled in the Viewer
  (OFL, `user_app/assets/fonts/`); `check_localisation.py` guards it and
  `user_app/test/myanmar_font_test.dart` smoke-tests rendering. Pixel
  goldens still need a Flutter-generated baseline.
- **Kotlin:** native player compiles in PR verify with the same
  configure script as release; ktlint runs non-blocking in Security
  Scan until triaged.

## Deferred, with owners' next step

- Set analyzer-info ceilings from the first CI counts; land the format
  commit; make format/scanners blocking after triage.
- Branch protection/rulesets + required `all-checks`, environment
  reviewer, manifest-signing key, LICENSE: owner decisions
  (docs/BACKEND_OPS_CHECKLIST.md).
- Split build-apks publish into its own job; separate signing keys at
  rotation; check in platform trees long-term (Q2-11).
- iOS distribution is **de-scoped** until the owner decides otherwise:
  simulator compile only, no codesign/TestFlight path (Q2-11).
- Convert source-text tests to behaviour tests opportunistically.
