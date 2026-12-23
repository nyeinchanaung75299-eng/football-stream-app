# Football Stream Suite

NCA is a Flutter Admin and Viewer suite for live matches, channels, highlights and announcements.

- `admin_app/` manages matches, channel sources and Viewer announcements. Production Admin login uses Firebase Auth with an approved Supabase Admin profile binding.
- `user_app/` loads public schedules and opens playable streams on Android, iOS and Web.
- `supabase/` contains the database schema, migration history, RLS policies and Edge Functions.
- `cloudflare/public-api/` serves public metadata and playback. `vercel/network-backup/` provides the no-VPN fallback on restricted networks.

## What is included

### Admin App
- Email/password admin login
- Dashboard
  - Upload Live
  - Upload Live Links
  - Edit & Delete Live
  - Highlights Management
- Match metadata upload
- Multiple HLS (`.m3u8`) / DASH (`.mpd`) links per match
- Activate/deactivate and delete matches
- Supabase-backed data

### User App
- Reads active matches
- Shows league / teams / kickoff
- Lets the user choose an active stream link
- Opens the stream in a player screen

> Use only streams you own or are authorized to distribute.

## 1. Create Supabase project

For a new project, open Supabase SQL Editor and run the base schema:

`supabase/schema.sql`

Then apply **all files in `supabase/migrations/` in filename order** before
publishing the apps or adding stream credentials. The base schema alone is not
the current production setup. Follow [Database migrations](docs/DATABASE_MIGRATIONS.md)
for fresh setup and existing-project history repair; do not replay historical
migrations on an existing production database.

Then create an Auth user with email/password.

After the user exists, promote it to admin:

```sql
insert into public.profiles (id, role)
select id, 'admin'
from auth.users
where email = 'YOUR_ADMIN_EMAIL'
on conflict (id) do update set role = excluded.role;
```

## 2. Run the apps locally

Use Flutter 3.50.3, the version pinned for CI. For local Web development:

```bash
cd admin_app
flutter pub get
flutter run -d chrome
```

```bash
cd user_app
flutter pub get
flutter run -d chrome
```

Use the [Admin platform setup](admin_app/PLATFORM_SETUP.md) and [Viewer platform setup](user_app/PLATFORM_SETUP.md) for native development. CI generates the native platform directories and adds the production player and notification integration. See [GitHub APK builds](GITHUB_BUILD.md) for the build and release workflow. Use [Customer profiles](docs/CUSTOMER_PROFILES_AND_BACKUPS.md) when preparing a separate backend and release repository.

Run `make test` with Node, Python, Flutter and Docker available. Use `make test-node`, `make test-python`, `make test-flutter` or `make test-db` to run an individual suite. See the [engineering documentation index](docs/README.md) for active guides.

## Surfaces

`admin_app/` + `user_app/` (Flutter), `packages/nca_shared/` (shared
Dart), `supabase/` (DB + Edge Functions), `cloudflare/` (public-api,
viewer-proxy, network-backup Workers), `vercel/` (no-VPN relay +
web-entry, free plan -- keep traffic off it), `tools/` (operator
pages), `scripts/` (guards, configure, operator tools). Release/gate
source of truth: [docs/QUALITY_GATES.md](docs/QUALITY_GATES.md) and
[RELEASE_BUILD.md](RELEASE_BUILD.md); other docs link there.

## Notes

- Do NOT put the Supabase service-role key in either app.
- RLS allows only users with `profiles.role = 'admin'` to create/update/delete content.
- Anonymous users can read published match metadata and safe stream counts.
  Raw playback URLs and keys remain behind the protected gateway.
- Test HLS and DASH on target devices before publishing a line.
- DRM-protected streams require the proper licensed DRM integration and cannot be handled by merely pasting a URL.

## V2: Own ClearKey / headers / WebView

`Upload Live Links` now supports:
- Resolution / server label
- HLS or MPD/DASH URL
- Referer header
- Origin header
- ClearKey `keyID` + `keyData` in HEX (Android)
- Optional WebView URL
- Player/WebView switch
- Player notification switch

For existing projects, follow [Database migrations](docs/DATABASE_MIGRATIONS.md). The V2–V9 standalone upgrade scripts are retired; do not execute historical SQL on the current database.

ClearKey is client-side DRM and is not strong key secrecy. For stronger protection use a licensed DRM system and license server.
