# Improvements backend API (F#75/#89, F#99, F#100)

Server contract for the Viewer/Admin clients. All routes exist on the
Cloudflare Worker (`football-api…`), the Vercel relay, and the Cloudflare
network-backup worker unless noted. Migration:
`20261222090000_imp_backend_controls_reports_health.sql` must be applied
before these routes return live data; before that `/app-config` fails
open to `{kill_switches:{}, banner:null}` and `/reports` returns 502.

## GET /app-config — banner + kill switches (F#100/F#99)

```json
{
  "ok": true,
  "kill_switches": {
    "soco": {"disabled": false, "reason_my": null, "reason_en": null,
             "disabled_until": null},
    "yyzb": {"disabled": true, "reason_my": "…", "reason_en": "…",
             "disabled_until": "2026-12-22T00:00:00Z"}
  },
  "banner": {
    "id": "uuid (changes on every set; use as the dismiss key)",
    "message_my": "…", "message_en": "…",
    "level": "info | warning | maintenance",
    "starts_at": null, "ends_at": null, "dismissible": true
  },
  "generated_at": "…"
}
```

- Cache: `public, max-age=30, s-maxage=60` + ETag. Poll at most once a
  minute; reuse the catalogue poll, do not add a new timer.
- `banner: null` when unset or outside its window. Dismiss locally by
  `banner.id`; a new announcement gets a new id and shows again.
- A disabled source returns HTTP 503 from its matches/streams routes:
  `{ok:false, code:"source_disabled", source, reason_my, reason_en,
  disabled_until}`. Show the reason instead of a generic error and do
  not retry in a loop. Soco cron refresh also stops while killed
  (saves KV puts).
- Direct Supabase fallback (no Worker): `POST /rest/v1/rpc/get_app_controls`
  with the publishable key returns the same `kill_switches`/`banner`.

Admin (authenticated, `is_admin()` checked in RPC):

- `set_source_kill_switch(p_source, p_disabled, p_reason_my,
  p_reason_en, p_disabled_until)` — sources: `soco yyzb cola fawa arena
  repository highlights`.
- `set_announcement_banner(p_message_my, p_message_en, p_level,
  p_starts_at, p_ends_at, p_dismissible)`, `clear_announcement_banner()`.
- Both return the fresh `get_app_controls()` payload.

## POST /reports — broken-line report (F#75)

Request (ids/category only; never send a stream URL or key):

```json
{
  "category": "not_opening | buffering | no_audio | wrong_match | other",
  "source": "live | channels | soco | yyzb | cola | fawa | arena | repository | highlights",
  "match_id": "uuid?", "channel_id": "uuid?", "line_id": "uuid?",
  "stream_link_id": "uuid?",
  "target_key": "source-browser line id when no uuid exists (A-Za-z0-9:_-)",
  "installation_id": "uuid? (dedup identity; not the installation secret)",
  "app_version": "9.8.x"
}
```

Response: `{ok:true, status:"ok"|"duplicate"}`; HTTP 429 with
`status:"cap"|"global_cap"` when rate-capped (10/hour/reporter,
10/min/IP at the Worker). One report per reporter+target per Myanmar
day; duplicates are a success from the user's point of view. Reporter
identity is stored only as a SHA-256 hash of IP + installation id.

## Admin report inbox (F#89)

- `admin_line_report_inbox(p_limit, p_include_resolved)` → JSON array
  grouped by target, most-reported first: `target_key, source,
  match_id, channel_id, channel_name, line_id, line_label,
  stream_link_id, reports, reporters, categories{…}, latest_at,
  resolved`. Last 30 days; unresolved only unless requested. No
  reporter hashes or chat ids are returned.
- `resolve_line_reports(p_target_key, p_note)` → count resolved.
- Telegram channel reports appear in the same inbox
  (`target_key = channel:<channel_id>:<line_id>`, category `other`).

## TV Channel Health scan (urgent fix)

Root cause and fix are documented at the top of the migration. After
deploy: "Check all" starts a job, the worker drains 24 lines/batch,
and a full scan also runs automatically every 2 hours
(`nca-channel-health-auto`, minute 7) so channels no longer sit stale
for weeks. Finished jobs older than 30 days are pruned by that cron.
