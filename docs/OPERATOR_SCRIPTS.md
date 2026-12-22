# Operator scripts (Q3-23)

Local/manual tools -- not run by CI unless noted. Review before use;
several handle private source data.

| Script | Purpose | When |
|---|---|---|
| `scripts/audit_repository_mpds.mjs` | Audit repository MPD entries | Before a repository import |
| `scripts/prepare_repository_mpd_import.mjs` | Prepare MPD import payload (`private_file.mjs` helper) | Repository import |
| `scripts/register_nca_telegram_webhooks.mjs` | Register Telegram webhooks/commands from a trusted terminal; alternative to Admin Connect Telegram Bots (docs/telegram-bots-setup.md) | Bot setup/repair |
| `scripts/diagnose_soco_feed.mjs` | Live Soco feed smoke (non-blocking in verify-performance-pr) | Source outage triage |
| `scripts/set_firebase_admin_claim.py` | Set/clear Firebase admin custom claim (private claim; runbook: docs/BACKEND_OPS_CHECKLIST.md; unit-tested, manual only) | Admin identity repair |
| `scripts/diagnose_public_football_sources.mjs` | Live public-source smoke (non-blocking in verify-performance-pr) | Source outage triage |

`cloudflare/public-api/wrangler.toml.example` is the secret-free
template for customer/new-account deploys; the real `wrangler.toml`
carries routes. Keep both (Q3-35).
