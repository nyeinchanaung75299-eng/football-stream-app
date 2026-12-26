# Changelog

Versioning policy (Quality-6):

- Each app's version source of truth is its `pubspec.yaml` `version:`
  (Admin `admin_app/pubspec.yaml`, Viewer `user_app/pubspec.yaml`).
  Workflow and artifact names are deliberately version-free
  (`Build Android APKs`, `NCA-Admin-Release-APKs`,
  `NCA-Viewer-Release-APKs`, `NCA-Web`) so they cannot go stale.
- CI derives `--build-name` from pubspec. `--build-number` remains
  `42000 + GITHUB_RUN_NUMBER`, shared by both apps, because Android
  update monotonicity depends on it never decreasing; do not switch to
  the pubspec `+N` build number without a migration that keeps every
  published versionCode below the next one.
- Tag each published update `viewer-v<version>` / `admin-v<version>`
  and add an entry below in the same PR that bumps pubspec.

## Admin 2.5.69

- Fix Live 2 MPD import matching club name variants: Live "Hull vs
  Liverpool FC" now matches the Live 2 "Hull City vs Liverpool" entry
  (exact whole-name aliases such as Hull City/Hull, Tottenham/
  Tottenham Hotspur, Leeds/Leeds United; Manchester City and
  Manchester United still never collide), so its DASH lines import
  instead of "MPD line မတွေ့ပါ". Kickoff window unchanged. The
  all-matches button label is now English "＋ Add all MPD". MPD
  detection also accepts `.mpd?token=...` / `.mpd#...` URLs (path
  check only, fake `.mpd` in an .m3u8 query still rejected).

## Admin 2.5.68

- Live Edit & Delete gains one-tap Live 2 MPD import: a compact
  "＋ MPD" button on each Live match and a "＋ အားလုံး MPD ထည့်"
  button for all Live matches. It matches the same fixture in the
  Live 2 (repository) catalogue by teams + kickoff, imports only
  MPD/DASH lines (never HLS) through the existing add_match flow,
  preserving key/referer/origin, dedupes existing lines, and reports
  exact added/already-existed/no-MPD counts. No server change, no
  added Vercel/KV usage.

## Viewer 9.8.49 / Admin 2.5.67

- Remaining-46 batch: Viewer realtime local merge, notification image
  DNS-rebinding guard, highlight resume completion, manifest What's New,
  low-end decode/prewarm, protected-share guard, background playback
  foreground service/MediaSession; Admin Edit Live zone label and Telegram
  status auto-load; Web gated relay app-config fallback, relay v3
  query-bound signature verification, CSP worker/manifest; backend soft-cap
  tightening and cron seed visibility; Telegram alert pagination and
  Myanmar captions/alerts; workflow heredoc extraction and publish_mode gate.
  No added Vercel/KV usage.

## Viewer 9.8.48 / Admin 2.5.66

- YYZB new Chinese team/league names now auto-translate for display in
  Admin, Viewer and server catalogues instead of staying Chinese:
  curated exact aliases still win first (plus Hekimoglu Trabzon, Isa
  Town, Chippa United), generic football terms translate (league/cup/
  division/women/youth/reserves/united/city and major cities), and any
  remaining characters become joined toneless pinyin from a bundled
  GB2312 table (e.g. 斯莫尔 -> Simoer, 迪拜祈祷 -> Dubai Qidao,
  未知联赛 -> Weizhi League). Live YYZB catalogue display names are now
  259/259 English (was 21 Chinese names left). Identity normalisation,
  source IDs and original_* metadata are unchanged; Myanmar/Thai names
  are untouched. No network translation API, no added Vercel/KV usage.

## Viewer 9.8.47 / Admin 2.5.65

- DasFootball Extended HL / Full Match: verified neither publishes a
  direct MP4/HLS link (Extended plays via the members endpoint with
  Gold-only download; Full Match is Gold sign-in only), so they still
  cannot be imported as lines. Admin highlight details now report
  Extended/Full availability and offer an "Open DasFootball page"
  fallback (the page opens on the Extended HL tab; Full Match sign-in
  happens there) instead of silently showing only the Normal line.
- System Health opened from Admin settings rendered giant red underlined
  monospace text overflowing the screen: the page was pushed without a
  Scaffold/Material ancestor, so every Text used Flutter's fallback
  style and the title overlapped the status bar. System Health (and
  Connection checks, same pattern) now own their Scaffold/AppBar/
  SafeArea; regression test pumps the bare route.
- YYZB Chinese team/league names now display in English in Admin and
  Viewer: 224 curated exact aliases added server-side and mirrored in
  both apps (e.g. 越南联 -> Vietnam V.League 1, 黄安嘉莱 -> Hoang Anh
  Gia Lai, 河静红林 -> Hong Linh Ha Tinh, 伊朗甲 -> Iran Azadegan
  League, 克尔曼 -> Mes Kerman, 帕尔斯布什尔 -> Pars Jonoubi Jam
  Bushehr). Live-catalogue English coverage rose from 56/351 to
  329/351 name fields; uncertain phonetic names stay original rather
  than guessed. No added Vercel/KV usage.
- Combat Sports screen no longer sticks on the loading spinner: the
  server combat catalogue now reads light hub rows, fetches streams only
  for combat events, and caches the grouped result per hub revision
  (previously every search/filter/page re-read all hub event rows with
  stream payloads and exceeded the gateway route timeout). Admin also
  gets a longer combat read budget and a hard load timeout that shows
  error + retry instead of spinning forever.

## Viewer 9.8.46 / Admin 2.5.64

- Next-audit 387-finding batch (351 done, 36 partial, 0 blocked):
  Viewer, Admin, Web+Vercel, Backend, Telegram and Quality/CI fixes
  integrated in one release. Playback/session state no longer leaks
  between matches, stale async player closes cannot tear down a new
  session, FLV reconnect respects pause/background, the web shell
  banner/kill-switch reads the Worker /app-config contract, and the
  lite page keeps a last-good cache with finished matches filtered.
- Backend/Telegram: rate-limit flood cap, Supabase migrations
  20261222150000_next_backend_audit and
  20261222151000_next_telegram, Edge Function hardening. Cloudflare
  stays preferred; Vercel remains the gated no-VPN fallback with no
  added KV writes or Vercel traffic.
- Quality/CI: signing fail-closed, coverage/size/ratchet gates and
  workflow-gate checks strengthened.

## Viewer 9.8.45

- Voice search accuracy: recognition always runs in en-US (team and
  channel names are English) and keeps up to five recognizer
  alternatives instead of only the top guess. Mishearings resolve
  through aliases (be in / bay in / BN -> bein, man you ->
  manchester united, spurs -> tottenham) and fuzzy nearest-match
  against loaded team/league/channel names ("chao sea" -> Chelsea),
  in match search and channel search alike; exact search behaviour is
  unchanged when a name matches directly.
- Web voice search: webkitSpeechRecognition in the web shell with
  feature detection, secure-context check and mic-permission error
  handling, using the same alternatives + alias/fuzzy resolution.
  Unsupported browsers, denied permission and installed-PWA limits
  fall back to text search with a specific message. Vercel deploy of
  the web bundle is deferred to the next quota day; the code merges
  with this batch and production web keeps the previous bundle until
  then.

## Admin 2.5.63

- Stream Detector browser: gambling/ad hijack guard strengthened after a
  TFlix page was hijacked to a 1xBet mirror. Gambling brand mirrors
  (1xBet and similar) and more ad/app-promo hosts are refused however the
  jump arrives (script, stolen tap on an invisible overlay, or server
  redirect); cross-site redirects are only honoured during the typed
  URL's initial load. Typed URLs, tapped links to ordinary sites,
  same-site navigation and m3u8/mpd sniffing are unchanged. Detector
  browser only; no Viewer or Vercel change.

## Viewer 9.8.44 / Admin 2.5.62

- Partials integration rebased onto 9.8.43: shared-widget tests,
  silent-catch cleanup and idempotent Admin actions.
- Backend/Telegram/quality: playback network bind v2 (HMAC, legacy
  v1 sessions still match), gateway legacy guard (Supabase migration
  20261222140000), Soco KV snapshot, wider probe/reminder handling,
  CI gates, Security-scanners branch-protection context and daily
  workflow-run cleanup.
- Web: inline ClearKey pairs scrubbed off source objects, query
  canonicalisation (middleware + relay mirror), relay slow-trickle
  abort and player.css minification. Vercel stays the gated no-VPN
  fallback; Cloudflare preferred when reachable.

## Viewer 9.8.43 / Admin 2.5.61

- Viewer: DVR seek-back window with behind-live label, Watch on TV/share fallback, voice search (system recognizer, no mic permission), home-screen match widget (no polling).
- Web player CSS split (critical inline + deferred player.css/shell.js); legacy inline ClearKey closed; relay aggregate byte budget; playback-token network bind tightened.
- Admin settings load/save errors surfaced with retry and reset-to-defaults; silent catches logged; duplicate shared widgets/endpoints merged into nca_shared.
- Native platform audit snapshots for Admin; branch-protection gate checks.

## Viewer 9.8.42 / Admin 2.5.60

- Player controls truly compact: 36dp flat top buttons, single flat Change-line chip, 40dp bottom row. Premium ink-teal/emerald/gold palette in Viewer and Admin with AA contrast.
- Faster loading and line reliability: DNS prewarm, faster watchdog/auto-switch, data-saver cap wired through, broken-line reports reach Admin, channel logos compressed.
- Admin settings complete (font, theme, compact, detector, copy format, timezone, cache clear), single-row chips, easier search.
- Notification dedupe/TTL, line-health reliability, cache/KV reductions.

## Viewer 9.8.41 / Admin 2.5.59

- Admin font tuned to middle size; bottom nav compact single-line labels (TV/Channels). Admin settings now include font size, theme, system health and backup shortcuts. Edit Live filter chips and Edit match/Links/menu each fit one row; Clone removed.

- Player Change-line chip is now one compact row, clear of playback controls (no double frame/overlap).

## Viewer 9.8.40

- Channels logos no longer stretched: decode by width only (aspect
  preserved), consistent padded contain-fit logo box with rounded
  corners on every channel card.

## Viewer 9.8.39 / Admin 2.5.58

- Improvement batch merged together: Viewer, Admin, web/Vercel relay,
  backend, Telegram bots and quality/CI guards.
- Viewer: Home favourites/countdown/share/calendar/report/search/resume,
  route pill, onboarding/what's-new and settings; quiet-hours foreground
  gate; local-first preferences (font scale, reduced motion, quiet hours);
  channels sort/initials/skeleton; highlights spoiler/duration/resume;
  Android and iOS player sleep/background/score/resume/lock/audio-only/
  report/external/double-tap seek/aspect-remember (iOS also stats/tracks
  and volume/brightness swipe). Compact layouts kept.
- Admin: noticeably larger fonts throughout (body, titles, subtitles and
  bottom navigation) after 2.5.57 still looked small; compact single-row
  layout kept; channel health scan failover fix.
- Web/Vercel: immutable stamped assets, hashed CanvasKit, external player,
  relay caps, lite/PWA/banner. Backend: controls, reports, health scan
  fix, KV and limiter hardening. Telegram: favourite alerts, inline
  search and daily digest.
- Routing/cost: Cloudflare stays preferred when reachable, Vercel remains
  the gated no-VPN fallback (gated channels retry, slower off-air poll,
  single Vercel host literal); ClearKey license POST for no-VPN DASH
  playback is preserved.
- Quality: shared Viewer/Admin code moved into `packages/nca_shared`
  (duplicate lib baseline 17 to 14) with re-export shims, silent catches
  logged, publish job split, drift SHA and stronger gates.

## Viewer 9.8.38 / Admin 2.5.57

- Audit3 fix-all batch (286 findings): Viewer, Admin (including slightly
  larger readable Admin fonts), web/Vercel relay, backend, Telegram bots
  and quality/CI guards merged together with nothing left behind.
- Routing/cost: Cloudflare stays preferred when reachable, Vercel remains
  the gated no-VPN fallback; query canonicalisation (including highlights
  and logo parameters), cheap-response caps and cache budgets reduce
  Vercel invocations and Cloudflare KV writes. ClearKey license POST for
  no-VPN DASH playback is preserved.
- Compact layouts kept: single-row bottom nav, no Live-tab search bar or
  heading, compact player controls and source-tab spacing.

## Admin 2.5.56

- Pop-up Restricted Player now works on Android/iOS: the source page loads
  in an embedded WebView with pop-ups/new windows denied (previously it
  showed "available in NCA Admin Web" only). This is the reliable test path
  for Roxie HLS lines whose Cloudflare-fronted host refuses standalone
  player requests; the DASH line remains first in the detector list.
- Test Stream sends a mobile-browser User-Agent with Referer/Origin.

## Viewer 9.8.37 / Admin 2.5.55

- Audit2 APK batch: Cloudflare/independent routes first with Vercel as the
  gated last fallback (never Vercel-first), bounded retries/deadlines, and
  ClearKey license POST preserved for no-VPN DASH playback.
- Viewer: update-check newest-manifest/ABI handling, metadata-only
  highlights cache, sanitised diagnostics, persistence and compact-layout
  fixes (V1-V44).
- Admin: VPN-aware routing and gateway write safety, secret masking and
  share/copy guards, compact UI, TFlix detector replacing Arena Koora, and
  line copy menu with Key ID/Key Data.
- Audit2 workflow/binary batch: Verify Apps PR gate with quality
  guards/coverage floor/aggregator, Security Scan and Drift Check
  workflows, job-scoped permissions, signing key decoded after tests,
  version-free workflow/artifact names, anchored publish tokens,
  cleanup retention, Dependabot grouping, size budgets, post-deploy
  smoke checks, manifest signing preparation (T9), bundled Noto Sans
  Myanmar font, compressed icons, complete Admin web platform,
  platform configure scripts with generated-tree verification.
- Earlier quality-gates round: analysis_options, coverage floors,
  guard/ratchet scripts and docs landed; the workflow wiring above is
  what actually enforces them. (A previous draft of this section
  claimed format/info-ratchet/scanner gates before they existed in CI;
  corrected here.)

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

## Viewer 9.8.31 / Admin 2.5.51

- Baseline recorded when this changelog was introduced; see git history
  and the feed release manifests for earlier releases.
