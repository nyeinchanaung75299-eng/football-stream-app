# Rollback runbook (Q2-28)

One-command rollback per production surface. Prefer rolling forward with
a fix when the bad change is understood; roll back when users are
affected and the cause is not yet clear. Never force-push `feed` or
`main` (see Q2-24 rulesets once enabled).

## Web viewer/admin (GitHub Pages + Vercel bundle)

- Pages: re-run **Build and Deploy Web Viewer** (workflow_dispatch) on
  the last good commit, or revert the bad commit on `main` and let the
  push deploy. Post-deploy smoke in the workflow verifies entrypoints.
- Vercel bundle: the feed branch holds
  `public/web-release/nca-web-build.tar.gz` + `latest.json`
  (source_commit/sha256). Restore the previous bundle by reverting the
  "Publish verified Vercel bundle" commit on `feed`, then redeploy
  Vercel web-entry per its README. Verify `latest.json` sha256 matches
  the tarball before deploying.

## Cloudflare public API

- `cd cloudflare/public-api && npx wrangler rollback` (or deploy the
  previous commit: checkout it and run the Deploy Cloudflare workflow
  via dispatch on that ref). Verify
  `https://football-api.nyeinchanaung.us.ci/health`.

## Cloudflare viewer-proxy / network-backup, Vercel relay/web-entry

- These deploy outside CI (Q2-05). Roll back from the provider
  dashboard deployment history, or redeploy the previous commit with
  the commands in each directory's README. The daily Drift Check
  workflow flags stale bundle/CI status but does not roll back.

## Supabase Edge Functions / migrations

- Functions: redeploy the previous commit's function directory with
  `supabase functions deploy <name>`. Migrations are forward-only:
  write a compensating migration; never edit an applied one.

## Android updater feed (Viewer/Admin APKs)

- Do **not** replace a published APK with an older versionCode: the
  signing gate blocks non-increasing publishes and installed apps will
  not downgrade. Publish a fixed build with a higher versionCode
  (`40000 + GITHUB_RUN_NUMBER` keeps increasing). If a bad manifest was
  published without a matching APK, restore the previous
  `latest.json`/`admin-latest.json` (+ `.sig`) from feed history in a
  new commit.

## Feed mirrors (matches/sources/EPG)

- Self-healing: sync-public-feed rewrites mirrors every 5 minutes and
  keeps last-good snapshots on upstream failure. For a corrupt mirror,
  revert the offending feed commit; the next sync overwrites it.

## After any rollback

- Note the incident, the rolled-back SHA, and the verification result
  in the alert issue the workflow opened (or open one).
