# NCA Telegram bots: secure setup

Bot usernames:
- Public Viewer: https://t.me/NCAFootballViewer_bot
- Private Admin: https://t.me/NCAPrivate_bot

The deployed bots require private credentials configured through your secret manager. Never put a token or password in chat, GitHub issues, source code, or a public URL.

## Implemented

- Viewer: /start, /menu, /today, /live, /schedule, /channels, /search <team>, /fav <team>, /favs, /unfav <team>, /reminders, /unsubscribe, /forgetme, /apk, /download, /build, /help (registry: `telegram_bot_commands.mjs`). Uses published football match metadata from NCA Supabase; no playback credentials. Replies, inline menu, reminder messages/buttons and the native `/commands` menu use Myanmar strings when Telegram reports `language_code=my` (native menu registered with `language_code: "my"`). Favorite-team alerts are opt-in (`/fav`, max 10 teams/chat): the reminder pulse queues a reminder for that team's published matches ~15 minutes before kickoff; cancelling that reminder is not undone by the favorite scan, `/unsubscribe` stops manual reminders only, and `/forgetme` deletes reminders, favorites and reports. Inline search (`@NCAFootballViewer_bot <team>` in any chat) is implemented, but Telegram requires the operator to enable inline mode once in BotFather (`/setinline` for @NCAFootballViewer_bot, any placeholder text); code alone cannot enable it.
- Private Admin: full command set in `telegram_bot_commands.mjs` (channels/categories/search/filter/manage, health/readiness/matches/broadcasts/match/mapmatch, subscribe/alerts/monitor/football, diagnostics/testbot/stats/logs/reports/digest/highlights, backup/backup_source, security, build, apk/apk_viewer/apk_admin). `/digest` shows a Myanmar daily summary (today's matches, broken lines/channels, report/reminder/delivery counts; Vercel/KV quota is not readable from the bot and the digest says so); `/digest on` opts in to one automatic copy per day at 08:00 MMT (sent in the 08:00–10:00 window, deduped per day), `/digest off` or `/unsubscribe` stops it. Admin native commands are scoped to each allowlisted chat only (`scope:{type:"chat"}`), not advertised to every Telegram user or every private chat. Connect deletes every enumerable stale command scope (`default`, `all_private_chats`, `all_group_chats`, `all_chat_administrators`, plus `my`/`en` language variants and per-chat language/chat-administrator variants) before setting per-chat scopes, and reports if more than 20 allowlisted IDs truncate the menu scope. A removed admin's old per-chat scope cannot be enumerated through the Bot API, so it may still display the menu; the handler allowlist is the security boundary and rejects that chat. Reads safe channel names, EPG IDs, stream *types* and health counts; never sends MPD URLs, key IDs, key data, referers, license URLs, service credentials or bearer tokens.
- Admin accepts only private chats from a numeric Telegram user ID on a server-side allowlist. /whoami alone displays the caller's own ID to help pair.
- Telegram webhook secret is checked on every POST. Supabase gateway JWT verification is disabled only for these bot endpoints, because Telegram sends a separate webhook secret.
- Private Admin management actions require its allowlist and confirmation.
- Viewer Today/Live/Schedule queries apply the time window before pagination. Each match has a Watch link and an explicit **Remind me** action; `/reminders` manages subscriptions and `/unsubscribe` cancels them.
- Channel options in Viewer include **Report broken line**, opening the Viewer bot to choose a line and confirm. Reports are visible in Admin **Health → flag icon** and private bot `/reports`.
- Mutation and expensive updates lease `update_id` in server-only storage (read-only commands fail open under rate limits). Completed updates are acknowledged without repeating commands; failed deliveries can retry.

## APK downloads and Telegram command menu

- Viewer: `/start` or `/menu` opens inline Today, Live, Schedule, Channels, Reminders, Viewer APK, and Build buttons. `/apk` or `/download` sends the latest published **Viewer ARM64 APK** as a Telegram document in a private chat.
- Private Admin (allowlisted Telegram user IDs only): `/apk` displays **Viewer APK** and **Admin APK** buttons. `/apk_viewer` and `/apk_admin` deliver the respective signed-release APK documents.
- Native Telegram `/commands` menu at the message input bar is configured using `setMyCommands` and `setChatMenuButton` via the authenticated Admin **Connect Telegram Bots** action, or `scripts/register_nca_telegram_webhooks.mjs` on a trusted terminal. Simply deploying the Edge Functions does not set the BotFather command menu; rerun connection once after deploying.
- APK content is downloaded only from the fixed public NCA GitHub **feed** release paths and checked against the published release manifest's exact URL, ARM64 ABI, byte length, SHA-256 and build metadata **before** being uploaded via Telegram multipart `sendDocument`. Sending `.apk` by URL is not reliably supported by the Telegram Bot API. 45 MiB maximum accepted by the bot as an extra margin below Telegram's 50 MB document upload limit.
- Upload failure, stale/mismatched manifest or digest mismatch returns an error **without forwarding an unchecked file**. No tokens, stream keys or raw stream URLs appear in APK messages. The private Admin allowlist is enforced before fetching any APK; the Viewer accepts only private-chat APK delivery to avoid flooding groups.
- **Important:** GitHub release signing must be stable. A SHA-verified newly published APK is not proof its Android signing certificate matches an older installed APK. If the certificates differ, Android will still reject an in-place update. Do not tell users to uninstall before protecting local app data.
- Use the existing signing-gated publish workflow to update release manifests. Bot commands read already published APKs; they never build, sign, publish or deploy anything themselves. Repeat requests reuse Telegram's stored `file_id` for the same release SHA (persisted in `nca_bot_file_cache`) and are cooled down per chat (APK 2 min, source backup 10 min, claimed atomically in the DB when available). The SHA check proves the bytes match the feed manifest; it is not a signature over the manifest.

**Validation before production:** run `node --test scripts/test_telegram_apk_delivery.mjs scripts/test_nca_telegram_bots.mjs scripts/test_telegram_connect.mjs supabase/functions/_shared/nca_private_admin_bot.test.mjs`, deploy `telegram-viewer`, `telegram-admin`, and `telegram-connect`, run the authenticated Connect Telegram Bots action, and manually check private `/apk`, `/apk_viewer`, `/apk_admin` (including Admin allowlist rejection) in real Telegram clients. Verify byte size/version and installation compatibility on a device using the existing signing certificate.

## Configure secrets in Supabase Dashboard

Open Supabase Dashboard > project woggzixprvyjnfjzsglz > Edge Functions > Secrets. Add:

1. TG_VIEWER_BOT_TOKEN — BotFather token for @NCAFootballViewer_bot
2. TG_VIEWER_WEBHOOK_SECRET — a unique random string of letters, digits, underscores or dashes
3. TG_ADMIN_BOT_TOKEN — BotFather token for @NCAPrivate_bot
4. TG_ADMIN_WEBHOOK_SECRET — a DIFFERENT unique random string
5. TG_ADMIN_USER_IDS — comma-separated numeric Telegram user IDs allowed to use the Admin bot (non-numeric entries fail Connect)

Optional: `TG_VIEWER_WEBHOOK_SECRET_PREV_EXPIRES_AT`/`TG_ADMIN_WEBHOOK_SECRET_PREV_EXPIRES_AT` (ISO time after which the previous webhook secret stops being accepted); `NCA_RELEASE_MANIFEST_PUBLIC_KEY` + `NCA_EXPECTED_SIGNING_CERT_SHA256` enable release-manifest signature/cert verification in both bots (fail-closed when set); `NCA_MIN_VIEWER_BUILD`/`NCA_MIN_ADMIN_BUILD` set a rollback floor; `TG_VIEWER_BOT_USERNAME`/`TG_ADMIN_BOT_USERNAME` override the getMe-derived username (normally unnecessary — rename in BotFather, set the matching `TG_*_BOT_USERNAME` secret to the new name, then rerun Connect).

The Edge Functions use existing server-only SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY. NEVER put the service-role key or any of the five secrets in Flutter Web, GitHub source files, or Telegram messages.

For first-time pairing, configure the four bot tokens/secrets, deploy both functions and register webhooks, then privately send /whoami to @NCAPrivate_bot. Copy the numeric ID from your *own Telegram chat* into TG_ADMIN_USER_IDS. The bot responds to /whoami even before allowlisting.


## One-click setup from the Admin website (recommended)

After saving the four BotFather/webhook secrets to Edge Functions Secrets:

1. Open https://nyeinchanaung75299-eng.github.io/football-stream-app/admin/ and sign in as an authorized Admin.
2. From **Controls**, scroll to **Telegram Integration → Connect Telegram Bots**.
3. Tap **CONNECT TELEGRAM BOTS**. The server verifies your Supabase session, checks `profiles.role = admin`, privately verifies both BotFather usernames, then registers both Telegram webhooks. No token is sent to your browser or to GitHub.
4. Open @NCAFootballViewer_bot and send `/start`.
5. Open @NCAPrivate_bot and send `/whoami`. Add the returned *numeric user ID* as `TG_ADMIN_USER_IDS` in Supabase Secrets (not the username or chat link). Then send `/health` or `/bein`.
6. If the connection reports a missing/invalid secret, review the four saved secret names, check that webhook secret values are **different random 32–128 character strings** (not names of other secrets), and repeat the button.

Connection uses a separate `telegram-connect` Edge Function, accessible only after a validated NCA Admin session and role lookup. The Vercel Supabase relay passes the existing Admin JWT unchanged. It does not grant Admin access based on a Telegram username. The connect action is safe to repeat.

## Deploy and register

Deploy the three functions via CLI or the Supabase Dashboard (apply migrations first):
- supabase functions deploy telegram-viewer --project-ref woggzixprvyjnfjzsglz --no-verify-jwt
- supabase functions deploy telegram-admin --project-ref woggzixprvyjnfjzsglz --no-verify-jwt
- supabase functions deploy telegram-connect --project-ref woggzixprvyjnfjzsglz --no-verify-jwt

From a trusted local device, use scripts/register_nca_telegram_webhooks.mjs with all four TG_..._BOT_TOKEN and TG_..._WEBHOOK_SECRET environment variables set privately, plus `SUPABASE_URL` (required; production only via explicit `--prod`) and `TG_ADMIN_USER_IDS` for per-chat command scope. The script verifies both bots before registering either and verifies webhook URLs at the end. The script registers both HTTPS webhook URLs using Telegram Bot API setWebhook and prints only status, never tokens.

Validate:
- Viewer: /start, /today, /live
- Admin: /whoami; update allowlist; /start, /health, /bein, /build
- Test a different Telegram account: private Admin metadata must not be returned.

Use Telegram getWebhookInfo to troubleshoot if necessary. NEVER paste tokenized Bot API URLs into chat/screenshots.

## Reminder delivery and retention

Apply migrations in filename order before deploying these bot functions, including `20261221090000_audit2_telegram.sql`, `20261221120000_audit3_telegram.sql` and `20261221140000_improvements_telegram.sql` (reminder language, favorite teams, durable goal-score state, digest subscriptions; bot code tolerates these being absent pre-migration). The Viewer reminder pulse runs every 5 minutes, authenticated by its own private Vault secret, and drains due reminders in batches of 100 within a ~38-second budget (fixture lookups are cached per match), so a popular match's backlog does not spill past kickoff. The Admin pulse runs every 2 minutes with an overlap lease and 45-second budget; its stream probe fetches up to 160 oldest-first lines and processes adaptive waves of 12–24 within a 30-second probe budget, so large catalogs still rotate inside the 30-minute readiness window when probes are fast. A chat that blocked the bot has its reminders marked blocked (kept, cleared on unblock) instead of deleted. Admin alerts claim a dedupe row before sending: only a definitive Telegram 429 releases the claim for retry, while ambiguous failures (timeout/network/5xx) keep it, so an alert is never sent twice at the cost of possibly losing one ambiguous alert. Goal alerts use a durable per-match score baseline, so cold starts do not silently swallow goals. Viewers must choose each match or favorite team; there is no automatic mass subscription.

Reminders are sent approximately ten minutes before kickoff, subject to scheduler and Telegram availability. Subscribing within ten minutes schedules the next available pulse (within ~5 minutes, the viewer pulse cadence). Watch links bring the selected published match to the top of the Viewer; playback still requires a tap.

Retention (daily `nca-telegram-retention` cron): update-dedup records 48 hours, alert state 30 days, admin audit 90 days, delivery attempts 30 days, line reports 30 days, old reminders 7 days after due, score-state 3 days, stale finished-match mappings 7 days, search tokens/pending actions at expiry. Favorite teams and digest subscriptions are opt-in and kept until `/forgetme`, `/unsubscribe` or blocking the bot. Viewer `/forgetme` deletes that chat's reminders, favorites, reports and delivery cooldowns immediately (an admin abuse-blocklist entry is kept). Admin alert preferences are kept until `/unsubscribe` or the chat blocks the bot. No playback URLs or keys are included in reports, reminders, or browser history storage.

Private Admin channel/readiness alerts remain separate from Viewer reminders. Daily Viewer digests are not implemented. GitHub Pages and existing VPN/non-VPN routing are preserved. Channel/line counts change with the catalog; use Admin `/stats` for current numbers.

## Secret rotation / token compromise runbook

1. In BotFather, revoke the compromised bot token (`/revoke`) and generate a new one. A revoked token stops working immediately, so do this first on compromise.
2. Generate a new webhook secret (32–128 random letters/digits/`_`/`-`, different for Viewer and Admin).
3. In Supabase Edge Function Secrets, set `TG_<VIEWER|ADMIN>_WEBHOOK_SECRET_PREV` to the OLD webhook secret, then update `TG_<VIEWER|ADMIN>_BOT_TOKEN` and `TG_<VIEWER|ADMIN>_WEBHOOK_SECRET` to the new values. Handlers accept the previous secret during the rotation window so queued updates signed with it are not lost.
4. Deploy `telegram-viewer`, `telegram-admin`, `telegram-connect`, then run the authenticated **Connect Telegram Bots** action (or `scripts/register_nca_telegram_webhooks.mjs` with `SUPABASE_URL` set). Connect derives the project from `SUPABASE_URL`, reports per-bot partial state, and fails the Admin bot if `TG_ADMIN_USER_IDS` is empty. Optionally pin `TELEGRAM_EXPECTED_PROJECT_REF` so a wrong-project deploy cannot repoint the bots.
5. Verify with Admin `/testbot` and Viewer `/start`. After ~15 minutes with no errors, delete the `*_WEBHOOK_SECRET_PREV` secret (or set `*_WEBHOOK_SECRET_PREV_EXPIRES_AT` when rotating so it lapses automatically).
6. Scheduler pulse secrets rotate separately: set `prev_secret_sha256`/`prev_expires_at` on the scheduler row (`nca_viewer_scheduler` / `nca_bot_scheduler`) to the old hash with a short expiry, then replace the Vault secret and `secret_sha256`; the Viewer pulse caches hashes in-isolate for up to 5 minutes.

Setup verification (Supabase SQL editor): `select jobname, schedule, active from cron.job where jobname in ('nca-private-admin-pulse','nca-viewer-reminders','nca-telegram-retention');` and `select count(*) from public.nca_bot_scheduler;` — both crons active and one scheduler row means pulses are wired.

Structured logs to alert on: `secret_failure_threshold`, `telegram_dedup_completion_failed`, `viewer_reminder_pulse` / `admin_pulse` absence for >10 minutes, and `telegram_connect` failures.
