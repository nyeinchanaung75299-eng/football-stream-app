# Quality gates

What runs on every PR, and the deliberate ratchets behind it.

> **Wiring status (Q2-08/Q2-31):** the guard *scripts* and Makefile
> targets below exist and pass locally (`make quality-guards`,
> `make coverage-floor`), but several are not yet invoked by any
> `.github/workflows/` file — that wiring needs the workflow push
> (Q2-01). Until then, do not assume a gate below blocked a merge;
> check the workflow run. Known unwired: coverage floor, ratchet guard,
> test-wiring guard, docs guard, fakes-parity guard, live-network guard.

| Gate | Where | Blocking? |
|---|---|---|
| `flutter analyze` with `analysis_options.yaml` (flutter_lints) | Verify Apps, Build Android APKs, Deploy Web | Yes for warnings/errors; `--no-fatal-infos` until the pre-existing info baseline is triaged to zero, then remove the flag (Quality-2) |
| `flutter test --coverage` + coverage floor | Verify Apps (wiring pending, see above) | Floors in `scripts/coverage_floors.json` are 44% per app (measured ~48% on 2026-12-19) and only rise; `scripts/check_coverage_floor.py --app <app> <lcov>` fails closed on missing/empty lcov, including the admin segfault fallback path (Q2-08/Quality-12) |
| Node/Python suites + test-wiring guard | Verify Apps | Yes; every `scripts/test_*.mjs` must be workflow-referenced (Quality-11) |
| Ratchet guard | Verify Apps | Yes; silent catches, source-text asserts, https literals outside endpoint files, and >800-line Dart files may only shrink (`scripts/quality_ratchets.json`) |
| `dart format --set-exit-if-changed` | Verify Apps | Not yet: existing code is not format-clean. Land one repo-wide `dart format` commit, then remove `continue-on-error` (Quality-36) |
| CodeQL, gitleaks, shellcheck (errors) | Security Scan | Yes (Quality-7) |
| actionlint, ruff, `deno check` | Security Scan | Not yet: triage first findings, then remove `continue-on-error` (Quality-7/20). New actions are version-tagged; SHA-pin at the first Dependabot PR |
| Deploy workflows on PR | Build Android APKs, Deploy Web, Deploy Cloudflare | Build/verify only; every publish/deploy step requires `main` + push/dispatch (Quality-10) |

## Dependency policy (Quality-18/19)

- Caret ranges + committed lockfiles are the default. Exact pins are for
  packages whose upstream has broken us or is pre-release.
- `flutter_inappwebview` is pinned exact at `6.2.0-beta.3`: the admin
  detector depends on beta APIs (`InAppWebViewSettings`, JS handlers).
  Move to the first stable 6.x that compiles against Flutter 3.50.3 and
  passes the detector tests; do not float on `^...-beta`.
- Direct dependencies shared by both apps should declare the same
  constraint in both pubspecs (e.g. `url_launcher: 6.3.3`); regenerate
  both lockfiles in the same PR. Transitive skew between the two
  lockfiles (a handful of platform packages) is accepted until the
  shared-package extraction (see ARCHITECTURE.md).

## Test standards (Q2-17/Q2-19/Q2-22)

- **No live network in tests.** `scripts/test_*.mjs` must stub
  `globalThis.fetch` and call handlers in-process;
  `scripts/check_no_live_network_tests.py` enforces it. Live checks live
  in `scripts/diagnose_*.mjs` as one labelled non-blocking smoke with a
  fetch timeout. The DB test image is minor-pinned
  (`postgres:17.6`, `POSTGRES_TEST_IMAGE` override for deliberate
  upgrades only).
- **Source-text asserts are ratcheted, behaviour asserts are not.**
  `source_text_asserts` counts only `assert.match/doesNotMatch` on
  file contents (Q2-19 recount: 97, not 172). Keep textual asserts for
  true textual contracts (manifest/workflow/parity); convert the rest
  to behaviour tests and lower the ceiling in the same PR.
- **Mocking standard: hand-written fakes.** Both apps share
  `test/support/fakes.dart` (`FakeHttpClient`, `FakeClock`, ...). The
  copy in each app is deliberate duplication, accepted until a shared
  package exists; `scripts/check_test_support_parity.py` fails if the
  copies drift, so edit both identically. Do not add mocktail/mockito
  unless a concrete test needs generated mocks.
- **Local parity:** `make test` / `make quality-guards` /
  `make coverage-floor` / `make lint-python` / `make deno-check` are
  the entry points; each checks its toolchain version first
  (`scripts/check_toolchain.py`, Q2-34). CI should call these targets
  once the workflow wiring lands.

## Deferred, with owners' next step

- Remove `--no-fatal-infos` after info triage; make format/actionlint/
  ruff/deno blocking after their first triage.
- Split `build-apks.yml` into reusable verify/build/publish workflows
  (Quality-9 remainder); permissions are already job-scoped.
- Convert source-text tests to behaviour tests opportunistically; the
  ratchet prevents growth (Quality-14).
