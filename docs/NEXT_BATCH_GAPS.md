# Next-batch checklist — gap notes (items 1-36, 37-40, 46-52, 54-62, 64-72)

> **ARCHIVED (Q-19):** merged to main; status lines below are historical, not current.


Local-only audit of `next-viewer` (82c4b21) + `next-admin` (250daf7) on
top of d8a7779. Most items were already implemented in earlier batches;
this note records what was still missing, what this branch changed, and
what remains partial/blocked and why. No push/deploy was made.

## Fixed in this branch

- **15 Report broken line** — reports were only queued on-device +
  analytics; they never reached Admin. Now delivered to the existing
  Worker `POST /reports` (Cloudflare bases only, never Vercel), queued
  reports retry on the next report, ids/category only.
- **18 TFlix** — picker now labels TFlix "HLS (m3u8) only".
- **37 Silent catches** — Admin Dart `catch (_)` (80 sites) and Viewer
  silent `catchError` now log via redacted `logCaughtError`. The only
  remaining `catch (_)` are inside injected JS (cross-origin frames,
  expected) and are documented as such.
- **38 Dead branch** — `ENABLE_NO_VPN_FALLBACK` was never set by any
  build, so the GitHub Pages/raw mirror fallback never ran. The flag is
  removed and the mirror fallback is always on after gateway failure
  (Cola fixtures + source lists; combat has no mirror). No Vercel use.
- **39 Duplicate literals** — iOS player / Admin logo relay host
  literals now use the shared `legacyVercelHost`/`vercelBackupHost`
  constants. (Full lib de-duplication remains partial, see below.)
- **46 Audience preview** — count parsing accepts int/double/string
  (int-only check could show a false "could not verify").
- **48 Test-send code** — Admin helper told users to copy a code the
  Viewer no longer shows (Device-code section removed per user
  dislike). Long-pressing "What's new" in Viewer Settings now copies
  the test code (no new visible section); helper text explains it.
- **49/52 Reminder** — reminder language now resolves the system
  locale (was English for "system" choice); a Doze-delayed reminder
  within 30 min after kickoff shows "started" instead of being dropped.
- **59 Data saver logos** — logo decode width halves under data saver.
- **60 HD on Wi-Fi / warn** — HD-on-metered warning now applies on
  Channels, Live2/Soco/YYZB/Cola/Fawa and Highlights too (was Live
  only); Channels ranking also honours Wi-Fi-only-HD. A second unstable
  sort that discarded the data-saver ranking was removed.
- **62 Logo compress** — `public/channel-logos` capped at 256px and
  recompressed: 4.7 MB -> 0.8 MB, filenames unchanged.
- **64 Admin settings** — Viewer notifications entry added to Settings.
- **71 Broken lines** — Live Management summary is tappable to Channel
  Health detail.
- **72 Tool search** — multi-word search matches in any order
  ("live edit" finds "Edit & Delete Live"); clear button added.

## Partial / blocked (not claimed done)

- **10 Web player CSS/JS** — one inline `<style>` remains in
  `user_app/web/index.html`; `player.js` is already deferred. Further
  splitting needs a web build + live check (out of this local scope).
- **20 Playback token device/IP bind, 40 legacy ClearKey inline,
  47 gateway allowlist, 56 CDN cache-key, 58 KV writes** — backend/
  Worker scope. 40: `LEGACY_CLEARKEY_INLINE` defaults off in the
  Worker and inline keys are dropped when a license URL exists;
  removing the legacy path entirely needs old-APK usage data (owner
  decision), so it stays.
- **27 Player portrait/landscape, 94-style screenshot verify** — needs
  a device/screenshot pass; code is compact per 82c4b21 but not
  visually verified here.
- **39 Duplicate lib** — 14 diverged same-basename files remain
  (ratchet ceiling); only literals were unified here. Moving
  `football_english`/`repository_logo`/`resilient_logo` to
  `nca_shared` is feasible but a larger refactor.
- **51 Quiet hours** — foreground FCM alerts are suppressed; system
  tray delivery while killed and explicit kickoff reminders are
  OS/user-intent controlled and are not suppressed.
- **57 Viewer asset bandwidth** — no change; needs deploy-side
  measurement before/after.
- **61 Audio-only/background** — implemented in players; not
  device-verified here.
- **67 Channel save idempotency, 68 pagination, 69 detector
  filter/sort + Copy Key, 70 preview** — already present in base;
  server-side idempotency itself is backend scope.
