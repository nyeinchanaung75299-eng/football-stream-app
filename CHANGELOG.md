# Changelog

Versioning policy (Quality-6):

- Each app's version source of truth is its `pubspec.yaml` `version:`
  (Admin `admin_app/pubspec.yaml`, Viewer `user_app/pubspec.yaml`).
  Workflow and artifact names are deliberately version-free
  (`Build Android APKs`, `NCA-Admin-Release-APKs`,
  `NCA-Viewer-Release-APKs`, `NCA-Web`) so they cannot go stale.
- CI derives `--build-name` from pubspec. `--build-number` remains
  `40000 + GITHUB_RUN_NUMBER`, shared by both apps, because Android
  update monotonicity depends on it never decreasing; do not switch to
  the pubspec `+N` build number without a migration that keeps every
  published versionCode below the next one.
- Tag each published update `viewer-v<version>` / `admin-v<version>`
  and add an entry below in the same PR that bumps pubspec.

## Viewer 9.8.36 / Admin 2.5.54

- Android reads prefer Vercel on a direct connection and Cloudflare over
  VPN. Supported protected videos keep the alternate route for recovery.
- Viewer shows connection results as they arrive and checks a current
  API match before using the GitHub feed. Retry resets playback overrides.
- Admin uses the network preference for read-only gateway calls, guides,
  source scans and managed channel previews.

## Viewer 9.8.35 / Admin 2.5.53

- Live tab back to previous layout: no search bar, no group headings,
  match cards directly under the header, bottom nav HL label.
  Compact top spacing on Live 2/Soco/YYZB/ColaTV/Fawa tabs.
  Player top bar: back/title/Fit/rotate only, smaller Change-line pill.

## Viewer 9.8.34 / Admin 2.5.53

- Fallback: cached last-good data on all Viewer tabs (source snapshots
  kept 12 hours, stale rows filtered) plus bounded automatic background
  retry (10s/25s/60s, then stop) on timeout/outage. Client-side only;
  no extra polling and no added Vercel traffic. Device code section
  removed from Viewer settings (owner request). Player controls back
  to the previous compact layout (36dp top bar, 35dp seek row).

## Viewer 9.8.33 / Admin 2.5.53

- Regression fix: single-row Viewer bottom navigation restored (owner
  preference), Admin counts card removed, backend resilience hardening
  after the 2026-12-19 database outage.

## Viewer 9.8.32 / Admin 2.5.52

- Combined audit fix release: backend security hardening (ClearKey license
  sessions, installation registration, relay-aware rate limits), Viewer
  Myanmar localization/loading/playback recovery, Admin publishing safety
  and usability, CI quality gates. See PR #300.

## Unreleased

- Quality gates round 2 (2026-12-19): apps dart-formatted with blocking
  format check, info-lint baseline ratchet (admin 307->118, viewer
  118->47 infos), coverage floors 44% (measured ~48% both apps),
  ruff/deno/actionlint/node-syntax blocking in Security Scan, all
  workflow actions SHA-pinned, endpoint literals 56->23, silent
  catches logged (admin 107->101, viewer 57->53), giant-file splits
  (guide widgets, GitHub dialogs, saved highlights), lockfile skew
  zero. Also fixed an auto-match-channels authorization TDZ bug found
  by deno check.

- Quality gates: `analysis_options.yaml` in both apps, coverage floors,
  test-wiring and ratchet guards, security scanning workflow
  (CodeQL/gitleaks/actionlint/shellcheck), PR triggers for deploy
  workflows (publish steps remain main-only), explicit artifact
  retention everywhere, version-free workflow/artifact names.

## Viewer 9.8.31 / Admin 2.5.51

- Baseline recorded when this changelog was introduced; see git history
  and the feed release manifests for earlier releases.
