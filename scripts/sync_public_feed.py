#!/usr/bin/env python3
import json
import os
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime, timezone

SUPABASE_URL = os.environ.get("SUPABASE_URL", "").strip()
PUBLISHABLE_KEY = os.environ.get("SUPABASE_PUBLISHABLE_KEY", "").strip()

if not SUPABASE_URL or not PUBLISHABLE_KEY:
    raise SystemExit("SUPABASE_URL and SUPABASE_PUBLISHABLE_KEY are required")

MATCH_SELECT = """
id,source,league,home_team,away_team,home_logo_url,away_logo_url,
kickoff_at,is_live,sort_order,home_score,away_score,status_short,
status_elapsed,is_finished,is_featured,publish_state,
last_score_sync_at,updated_at
""".replace("\n", "").replace(" ", "")

headers = {
    "apikey": PUBLISHABLE_KEY,
    "Accept": "application/json",
    "User-Agent": "football-stream-public-feed/5.0",
}
# Optional shared secret for public-feed-lines (Backend-7). Set the same
# value as the FEED_SYNC_SECRET function secret and workflow secret.
_feed_secret = os.environ.get("FEED_SYNC_SECRET", "").strip()
if _feed_secret:
    headers["x-feed-sync-secret"] = _feed_secret

MAX_RESPONSE_BYTES = 8 * 1024 * 1024
PAGE_SIZE = 500
MAX_PAGES = 20


def get_json(stage, url):
    # Supabase reads occasionally time out transiently; retry with backoff
    # instead of failing the whole feed sync (and leaving a stale snapshot).
    last_reason = "connection failed"
    for attempt in range(3):
        started = time.monotonic()
        request = urllib.request.Request(url, headers=headers)
        try:
            with urllib.request.urlopen(request, timeout=30) as response:
                raw = response.read(MAX_RESPONSE_BYTES + 1)
                if len(raw) > MAX_RESPONSE_BYTES:
                    raise SystemExit(f"Public feed: {stage} exceeded the response size limit")
                payload = json.loads(raw.decode("utf-8"))
        except urllib.error.HTTPError as error:
            # 4xx will not fix itself; 5xx may be transient.
            if error.code < 500:
                raise SystemExit(f"Public feed: {stage} HTTP {error.code}")
            last_reason = f"HTTP {error.code}"
        except urllib.error.URLError as error:
            last_reason = "timed out" if isinstance(error.reason, TimeoutError) else "connection failed"
        except TimeoutError:
            last_reason = "timed out"
        except (UnicodeError, json.JSONDecodeError):
            last_reason = "invalid JSON response"
        else:
            elapsed = time.monotonic() - started
            print(f"Public feed: {stage} completed in {elapsed:.2f}s", file=sys.stderr)
            return payload
        elapsed = time.monotonic() - started
        print(f"Public feed: {stage} {last_reason} after {elapsed:.2f}s (attempt {attempt + 1}/3)", file=sys.stderr)
        if attempt < 2:
            time.sleep(5 * (attempt + 1))
    raise SystemExit(f"Public feed: {stage} {last_reason} after 3 attempts")


def get_rows(stage, url):
    rows = []
    for page in range(MAX_PAGES):
        payload = get_json(stage, f"{url}&limit={PAGE_SIZE}&offset={page * PAGE_SIZE}")
        if not isinstance(payload, list):
            raise SystemExit(f"Public feed: {stage} did not return a list")
        rows.extend(payload)
        if len(payload) < PAGE_SIZE:
            return rows
    raise SystemExit(f"Public feed: {stage} exceeded the page limit")


def contains_private_fields(value):
    if isinstance(value, dict):
        private = {"keyid", "keydata", "clearkey", "privatekey", "servicerolekey"}
        for key, item in value.items():
            normalized = key.lower().replace("_", "").replace("-", "")
            if (normalized in private and item) or contains_private_fields(item):
                return True
    if isinstance(value, list):
        return any(contains_private_fields(item) for item in value)
    return False


match_params = {
    "select": MATCH_SELECT,
    "is_active": "eq.true",
    "publish_state": "eq.published",
    "is_featured": "eq.true",
    "order": "kickoff_at.asc,sort_order.asc,id.asc",
}

match_url = (
    SUPABASE_URL.rstrip("/")
    + "/rest/v1/matches?"
    + urllib.parse.urlencode(match_params)
)

counts_url = (
    SUPABASE_URL.rstrip("/")
    + "/rest/v1/match_stream_counts?"
    + urllib.parse.urlencode(
        {
            "select": "match_id,stream_count",
            "order": "match_id.asc",
        }
    )
)

data = get_rows("featured matches", match_url)
counts = get_rows("stream counts", counts_url)

backup_lines = get_json(
    "public-feed-lines",
    SUPABASE_URL.rstrip("/")
    + "/functions/v1/public-feed-lines"
)

if not isinstance(backup_lines, dict) or backup_lines.get("ok") is not True:
    raise SystemExit("Safe stream backup function did not return a valid payload")

raw_backup_lines = backup_lines.get("lines")
if not isinstance(raw_backup_lines, list):
    raise SystemExit("Safe stream backup function did not return a line list")

count_by_match = {}
for row in counts:
    if not isinstance(row, dict):
        continue
    match_id = str(row.get("match_id") or "").strip()
    if not match_id:
        continue
    try:
        count_by_match[match_id] = max(0, int(row.get("stream_count") or 0))
    except (TypeError, ValueError):
        count_by_match[match_id] = 0

backup_by_match = {}
for line in raw_backup_lines:
    if not isinstance(line, dict):
        continue
    match_id = str(line.get("match_id") or "").strip()
    stream_url = str(line.get("stream_url") or "").strip()
    if not match_id or not stream_url:
        continue
    backup_by_match.setdefault(match_id, []).append(line)

safe_data = []
for row in data:
    if not isinstance(row, dict):
        continue

    clean = dict(row)
    match_id = str(clean.get("id") or "").strip()
    direct_lines = backup_by_match.get(match_id, [])
    clean["stream_count"] = count_by_match.get(match_id, 0)
    clean["public_stream_count"] = len(direct_lines)
    clean["stream_links"] = direct_lines
    safe_data.append(clean)

combat_schedule = get_json(
    "combat schedule", SUPABASE_URL.rstrip("/") + "/rest/v1/rpc/get_viewer_combat_schedule"
)
if not isinstance(combat_schedule, list):
    raise SystemExit("Combat schedule unavailable")
safe_data.extend(combat_schedule)

out = sys.argv[1] if len(sys.argv) > 1 else "matches.json"

if contains_private_fields(safe_data):
    raise SystemExit("Public feed contains private fields. The existing snapshot was preserved.")

temporary_output = None
try:
    with tempfile.NamedTemporaryFile(
        mode="w", encoding="utf-8", dir=os.path.dirname(os.path.abspath(out)), delete=False,
    ) as fh:
        temporary_output = fh.name
        json.dump(safe_data, fh, ensure_ascii=False, separators=(",", ":"))
    os.replace(temporary_output, out)
finally:
    if temporary_output and os.path.exists(temporary_output):
        os.unlink(temporary_output)

print(
    json.dumps(
        {
            "ok": True,
            "matches": len(safe_data),
            "updated_at": datetime.now(timezone.utc).isoformat(),
            "output": out,
            "public_feed": "metadata-plus-safe-non-keyed-direct-backups",
            "backup_lines": sum(len(v) for v in backup_by_match.values()),
        }
    )
)
