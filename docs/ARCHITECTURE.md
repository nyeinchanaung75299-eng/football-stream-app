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

1. **Shared package** `packages/nca_shared` exists with 8 lib files
   (apk_action, error_logging, myanmar_time, network_endpoints,
   tab_swipe_region, theme_controller, theme_mode_button, vpn_route);
   CI triggers both apps on `packages/**` and the customer export
   allowlist ships `packages/` (both 2026-12-19 blockers are done).
   Continue moving the 10 remaining diverged duplicates into it
   (duplicate-lib ratchet, Q-10).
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
   10 giant Dart files remain (18 all-surface), largest `user_app` `home_page.dart`.
4. **Check in platform trees** with CI patches applied as real files, or
   keep generation but move every inline patch into versioned, tested
   scripts under `scripts/`. (Quality-3) 4 inline Python
   heredocs remain across workflows (ratchet ceiling 4, Q-13); extract them one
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
