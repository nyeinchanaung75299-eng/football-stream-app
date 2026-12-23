# NCA engineering documentation

## Setup and releases

- [Project README](../README.md)
- [Contributing](../CONTRIBUTING.md)
- [GitHub APK builds](../GITHUB_BUILD.md)
- [Release builds](../RELEASE_BUILD.md)
- [Android update signing](android-update-signing.md)
- [Database migrations](DATABASE_MIGRATIONS.md)
- [Customer profiles and backups](CUSTOMER_PROFILES_AND_BACKUPS.md)
- [Telegram bot provisioning](telegram-bots-setup.md)
- [API-Football setup](../API_FOOTBALL_SETUP.md)

## Operations and verification

- [Backend ops checklist](BACKEND_OPS_CHECKLIST.md)
- [Backend/API improvements](IMPROVEMENTS_BACKEND_API.md)
- [Next-batch checklist gap notes](NEXT_BATCH_GAPS.md)
- [Remaining web/backend partials](REMAIN_WEB_BACKEND.md)
- [Web partials status](PARTIAL_WEB.md)
- [Viewer cast/DVR/voice/widget](VIEWER_CAST_DVR_VOICE_WIDGET.md)
- [Audit-2 remainders status](AUDIT2_REMAINDERS.md)
- [Remaining items assessment](REMAINING_ITEMS.md) — inappwebview pin, native snapshot, dedupe, silent catches, goldens, settings, branch protection, old PRs, WAF
- [Audit2 owner decisions](AUDIT2_OWNER_DECISIONS.md) — LICENSE, backup privacy, ops-secret status, branch protection
- [Rollback runbook](ROLLBACK.md)
- [Playback routes and cost](PLAYBACK_ROUTE_COST.md)
- [iOS playback tests](IOS_PLAYBACK_TESTING.md)
- [System monitor](SYSTEM_MONITOR.md)
- [Adding source providers](NEW_SOURCE_SUPPORT.md)

## Quality and architecture

- [Operator scripts](OPERATOR_SCRIPTS.md) — local/manual tools index
- [Quality gates](QUALITY_GATES.md) — lint/format/coverage/ratchet policy and deferred items
- [Architecture](ARCHITECTURE.md) — current shape and the incremental target
- [Channel logos](CHANNEL_LOGOS.md) — why `public/channel-logos/` stays in git for now
- [Changelog](../CHANGELOG.md) — versioning policy and release notes

## Archive

Dated audit, design and incident notes live in [`archive/`](archive/) and
describe the code at the time they were written. They are history, not
current procedure; check the living guides above first. Do not copy an
archived doc back into `docs/` — `scripts/check_docs.py` (Q2-31) fails on
duplicates, unindexed living docs, and broken relative links.
