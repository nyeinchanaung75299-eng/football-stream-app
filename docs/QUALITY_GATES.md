# Quality gates

What runs on every PR, and the deliberate ratchets behind it.

| Gate | Where | Blocking? |
|---|---|---|
| `flutter analyze` with `analysis_options.yaml` (flutter_lints) | Verify Apps, Build Android APKs, Deploy Web | Yes for warnings/errors; `--no-fatal-infos` until the pre-existing info baseline is triaged to zero, then remove the flag (Quality-2) |
| `flutter test --coverage` + coverage floor | Verify Apps | Yes; floors in `scripts/coverage_floors.json` start at 1% and only rise (Quality-12) |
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

## Deferred, with owners' next step

- Remove `--no-fatal-infos` after info triage; make format/actionlint/
  ruff/deno blocking after their first triage.
- Split `build-apks.yml` into reusable verify/build/publish workflows
  (Quality-9 remainder); permissions are already job-scoped.
- Convert source-text tests to behaviour tests opportunistically; the
  ratchet prevents growth (Quality-14).
