# Architecture (current shape and target)

## Today

- `admin_app/` and `user_app/` are separate Flutter apps with duplicated
  modules (theme, update installer, route policy, logo, analytics,
  endpoint files). Screens often talk to Supabase/HTTP directly and use
  `setState`; JSON maps flow untyped from network to widget.
- `cloudflare/public-api/` is the preferred public route; Vercel
  (`vercel/network-backup/`) is the gated, delayed no-VPN fallback and
  must not gain traffic (free plan). Supabase holds data/auth/Edge
  Functions. The `feed` branch carries published APKs/manifests and
  public JSON mirrors.
- Android/iOS platform trees are generated in CI and patched by scripts;
  see each app's `PLATFORM_SETUP.md`.

## Incremental target (no big-bang rewrite)

1. **Shared package** `packages/nca_shared` exists (error_logging,
   vpn_route; own analysis_options + tests; CI triggers both apps on
   `packages/**`). Continue moving duplicated modules into it:
   `network_endpoints`/`backend_endpoint`, theme, and
   `error_logging`; app-specific deltas become parameters. (Quality-16)
   Blockers to handle in the same PR, found 2026-12-19: the customer
   export allowlist (`scripts/customer_profile.py` `ALLOWED`) only ships
   `admin_app/`/`user_app/` subtrees, so `packages/` must be added there
   (with its tests) or customer builds break; and workflow `paths:`
   filters do not include `packages/**`, so a shared-only PR would skip
   Verify Apps. Until then the duplicated files keep identical public
   APIs (endpoint constants, `logCaughtError`) to make extraction
   mechanical.
2. **Typed models + repositories** per domain (matches, channels,
   highlights): screens consume models, repositories own Supabase/HTTP
   and JSON parsing. Add one domain at a time when touching it.
   (Quality-17) Precedent: `TvScheduleGuide`/`TvScheduleChannel`/
   `TvScheduleProgramme` in admin `tv_schedule_service.dart` (typed
   `fromJson`, service owns HTTP); copy that shape for the next domain
   rather than inventing a framework.
3. **Split giant files** by extracting services/controllers first
   (testable), then sub-widgets. The ratchet guard caps the count of
   >800-line Dart files; lower it as splits land. (Quality-15) Done
   2026-12-19: `my_channels_guide_page.dart` 825 -> 471 lines
   (widgets in `widgets/my_channels_guide_widgets.dart`, with tests);
   9 giant files remain, largest `user_app` `home_page.dart`.
4. **Check in platform trees** with CI patches applied as real files, or
   keep generation but move every inline patch into versioned, tested
   scripts under `scripts/`. (Quality-3) Still 17 inline Python
   heredocs across workflows (8 in `build-apks.yml`); extract them one
   workflow at a time with a CI run per extraction -- they patch
   generated Gradle/manifest files, so a silent anchor break only shows
   up in a real build.
5. **Tests**: widget tests for auth gate/login and the top admin flows
   using `test/support/fakes.dart`; one integration smoke per app.
   Coverage floors ratchet up as these land. (Quality-13/34)

## Invariants

- Cloudflare preferred, Vercel fallback only; loading speed first.
- Raw playback URLs/keys stay behind the protected gateway.
- Published updates must pass the signing/versionCode gate; PRs never
  publish.
