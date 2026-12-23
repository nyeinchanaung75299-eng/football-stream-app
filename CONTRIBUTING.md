# Contributing

## Workflow

1. Branch from `main`; open a PR against `main`. Never push release or
   publish commits directly.
2. PRs run **Verify Apps** (Admin + Viewer analyze/test/coverage, Node and
   Python suites, debug APK compile), **Security Scan**, and build-only
   runs of the deploy workflows. Publishing/deploying only happens from
   `main` (see `GITHUB_BUILD.md` / `RELEASE_BUILD.md`).
3. Run the local suites before pushing:

   ```bash
   make test-node test-python quality-guards
   cd admin_app && flutter analyze && flutter test
   cd user_app && flutter analyze && flutter test
   ```

## Rules that keep production safe

- Never commit secrets, `.env*`, `*.jks`/`*.keystore`, `key.properties`,
  generated `android/`/`ios/` trees, or customer private profiles. The
  release-source hygiene check rejects them; gitleaks, ShellCheck and
  ruff serious rules (E9/F) are **blocking** in Security Scan, while
  CodeQL/full-ruff/deno/ktlint still run non-blocking until the
  2027-01-31 triage deadline (docs/QUALITY_GATES.md).
- Do not increase Vercel usage. Cloudflare is the preferred route; Vercel
  is the gated no-VPN fallback on a free plan. Loading speed is a top
  priority — call out any change that adds a network hop or payload.
- New `scripts/test_*.mjs` files must be wired into a workflow
  (`scripts/check_test_wiring.py` enforces this).
- Ratchet ceilings in `scripts/quality_ratchets.json` and coverage floors
  in `scripts/coverage_floors.json` may only move in the improving
  direction. See `docs/QUALITY_GATES.md`.
- Bump the app version in `pubspec.yaml` and add a `CHANGELOG.md` entry
  in the same PR for user-visible changes.

## License

This repository is licensed under the MIT License; see `LICENSE`
(copyright holder: the repository account `nyeinchanaung75299-eng`).
Customer builds distributed from this code carry the same MIT terms for
the source; signing keys, backend credentials, customer profiles and
operational data are not part of the licensed source and are never
included. See `docs/AUDIT2_OWNER_DECISIONS.md` (Q2-32).
