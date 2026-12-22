#!/usr/bin/env python3
"""Publish the public match-feed snapshot (B2-37).

The publishable key and optional feed secret are only ever sent to an
HTTPS Supabase host on the allowlist, redirects may not leave that host,
and a truncated or count-mismatched backup payload fails the sync so the
previous snapshot is preserved instead of publishing partial data as ok.
"""
import json
import os
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from datetime import UTC, datetime

MATCH_SELECT = """
id,source,league,home_team,away_team,home_logo_url,away_logo_url,
kickoff_at,is_live,sort_order,home_score,away_score,status_short,
status_elapsed,is_finished,is_featured,publish_state,
last_score_sync_at,updated_at
""".replace("\n", "").replace(" ", "")

MAX_RESPONSE_BYTES = 8 * 1024 * 1024
PAGE_SIZE = 500
MAX_PAGES = 20


def validate_supabase_url(raw_url, environ=None):
    """Return the normalized base URL or raise SystemExit.

    Only HTTPS on a *.supabase.co host (or an exact host named in
    SUPABASE_HOST_ALLOWLIST for a custom Supabase domain) may receive the
    publishable key / feed secret. Credentials, paths, queries and
    non-standard ports in the configured URL are rejected.
    """
    environ = os.environ if environ is None else environ
    parsed = urllib.parse.urlparse((raw_url or "").strip())
    host = (parsed.hostname or "").lower()
    allowlist = {
        item.strip().lower()
        for item in environ.get("SUPABASE_HOST_ALLOWLIST", "").split(",")
        if item.strip()
    }
    if (
        parsed.scheme != "https"
        or not host
        or parsed.username
        or parsed.password
        or parsed.path not in ("", "/")
        or parsed.query
        or parsed.fragment
        or parsed.port not in (None, 443)
        or not (host.endswith(".supabase.co") or host in allowlist)
    ):
        raise SystemExit(
            "SUPABASE_URL must be an HTTPS Supabase host "
            "(*.supabase.co or SUPABASE_HOST_ALLOWLIST)"
        )
    return f"https://{host}"


class SameHostRedirectHandler(urllib.request.HTTPRedirectHandler):
    """Never follow a redirect off the validated Supabase host.

    urllib would otherwise resend the apikey / x-feed-sync-secret headers
    to whatever host a redirect names.
    """

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        original = urllib.parse.urlparse(req.full_url)
        target = urllib.parse.urlparse(newurl)
        if target.scheme != "https" or target.netloc.lower() != original.netloc.lower():
            raise SystemExit(
                "Public feed: refusing redirect away from the Supabase host"
            )
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def build_opener():
    return urllib.request.build_opener(SameHostRedirectHandler())


DEADLINE = None  # B3-43 total budget, set in main()


def get_json(stage, url, headers, opener=None, sleep=time.sleep):
    # Supabase reads occasionally time out transiently; retry with backoff
    # instead of failing the whole feed sync (and leaving a stale snapshot).
    opener = build_opener() if opener is None else opener
    last_reason = "connection failed"
    for attempt in range(3):
        if DEADLINE is not None and time.monotonic() > DEADLINE:
            raise SystemExit(f"Public feed: {stage} exceeded the total deadline")
        started = time.monotonic()
        request = urllib.request.Request(url, headers=headers)
        try:
            timeout = 30
            if DEADLINE is not None:
                timeout = max(1, min(30, DEADLINE - time.monotonic()))
            with opener.open(request, timeout=timeout) as response:
                raw = response.read(MAX_RESPONSE_BYTES + 1)
                if len(raw) > MAX_RESPONSE_BYTES:
                    raise SystemExit(f"Public feed: {stage} exceeded the response size limit")
                payload = json.loads(raw.decode("utf-8"))
        except urllib.error.HTTPError as error:
            # 4xx will not fix itself; 5xx may be transient.
            if error.code < 500:
                raise SystemExit(f"Public feed: {stage} HTTP {error.code}") from error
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
            sleep(5 * (attempt + 1))
    raise SystemExit(f"Public feed: {stage} {last_reason} after 3 attempts")


def fetch_github_oidc_token(environ, opener=None):
    """Return a GitHub Actions OIDC JWT for public-feed-lines, or None.

    The runner exposes ACTIONS_ID_TOKEN_REQUEST_URL/TOKEN when the job has
    id-token: write. The function verifies the JWT against GitHub's JWKS
    and this repo/workflow claims, so no shared secret pairing is needed.
    """
    request_url = (environ.get("ACTIONS_ID_TOKEN_REQUEST_URL") or "").strip()
    request_token = (environ.get("ACTIONS_ID_TOKEN_REQUEST_TOKEN") or "").strip()
    if not request_url or not request_token:
        return None
    parsed = urllib.parse.urlparse(request_url)
    if parsed.scheme != "https" or not (parsed.hostname or "").endswith(
        ".actions.githubusercontent.com"
    ):
        raise SystemExit("Public feed: OIDC request URL host is not allowlisted")
    separator = "&" if parsed.query else "?"
    url = request_url + separator + "audience=nca-feed-sync"
    payload = get_json(
        "github-oidc", url,
        {"Accept": "application/json",
         "Authorization": f"Bearer {request_token}"},
        opener,
    )
    token = payload.get("value") if isinstance(payload, dict) else None
    if not token or not isinstance(token, str):
        raise SystemExit("Public feed: OIDC token response had no value")
    return token


def get_rows(stage, url, headers, opener=None):
    rows = []
    for page in range(MAX_PAGES):
        payload = get_json(stage, f"{url}&limit={PAGE_SIZE}&offset={page * PAGE_SIZE}", headers, opener)
        if not isinstance(payload, list):
            raise SystemExit(f"Public feed: {stage} did not return a list")
        rows.extend(payload)
        if len(payload) < PAGE_SIZE:
            return rows
    raise SystemExit(f"Public feed: {stage} exceeded the page limit")


def contains_private_fields(value):
    # B3-43 iterative scan with depth/node caps.
    private = {"keyid", "keydata", "clearkey", "privatekey", "servicerolekey"}
    stack = [(value, 0)]
    nodes = 0
    while stack:
        item, depth = stack.pop()
        nodes += 1
        if nodes > 200000 or depth > 12:
            return True  # fail closed on hostile nesting
        if isinstance(item, dict):
            for key, child in item.items():
                normalized = key.lower().replace("_", "").replace("-", "")
                if normalized in private and child:
                    return True
                stack.append((child, depth + 1))
        elif isinstance(item, list):
            stack.extend((child, depth + 1) for child in item)
    return False


COMBAT_FIELDS = {
    "id", "source", "league", "home_team", "away_team", "home_logo_url",
    "away_logo_url", "kickoff_at", "is_live", "sort_order", "home_score",
    "away_score", "status_short", "status_elapsed", "is_finished",
    "is_featured", "publish_state", "updated_at", "event_title",
    "source_civil_date", "stream_count", "public_stream_count", "stream_links",
}


def validate_backup_lines(backup_lines):
    """Reconcile the public-feed-lines payload or fail the sync.

    A truncated payload, a count that does not match the line list, an
    invalid line that would be silently dropped, or a duplicate line id
    all mean the backup is incomplete/corrupt: preserve the previous
    snapshot rather than publishing it as ok.
    """
    if not isinstance(backup_lines, dict) or backup_lines.get("ok") is not True:
        raise SystemExit("Safe stream backup function did not return a valid payload")
    if backup_lines.get("truncated") is True:
        raise SystemExit(
            "Safe stream backup is truncated; the existing snapshot was preserved."
        )
    if "truncated" not in backup_lines:
        # Pre-B2-34 backend without the flag; count reconciliation below
        # still applies. Deploy public-feed-lines to close this gap.
        print("Public feed: backup payload has no truncation flag", file=sys.stderr)
    raw_backup_lines = backup_lines.get("lines")
    if not isinstance(raw_backup_lines, list):
        raise SystemExit("Safe stream backup function did not return a line list")
    count = backup_lines.get("count")
    if not isinstance(count, int) or isinstance(count, bool) or count != len(raw_backup_lines):
        raise SystemExit(
            "Safe stream backup count does not match its line list; "
            "the existing snapshot was preserved."
        )
    seen_ids = set()
    for line in raw_backup_lines:
        if not isinstance(line, dict):
            raise SystemExit("Safe stream backup contains an invalid line")
        if not str(line.get("match_id") or "").strip() or \
                not str(line.get("stream_url") or "").strip():
            raise SystemExit("Safe stream backup contains an incomplete line")
        line_id = str(line.get("id") or "").strip()
        if line_id:
            if line_id in seen_ids:
                raise SystemExit("Safe stream backup contains a duplicate line id")
            seen_ids.add(line_id)
    return raw_backup_lines


def main(argv=None, environ=None, opener=None):
    global DEADLINE
    DEADLINE = time.monotonic() + 240  # B-39 deadline covers OIDC fetch too
    environ = os.environ if environ is None else environ
    argv = sys.argv if argv is None else argv
    supabase_url = validate_supabase_url(environ.get("SUPABASE_URL", ""), environ)
    publishable_key = environ.get("SUPABASE_PUBLISHABLE_KEY", "").strip()
    if not publishable_key:
        raise SystemExit("SUPABASE_URL and SUPABASE_PUBLISHABLE_KEY are required")

    headers = {
        "apikey": publishable_key,
        "Accept": "application/json",
        "User-Agent": "football-stream-public-feed/5.0",
    }
    # public-feed-lines auth: GitHub OIDC (primary, no shared secret) or a
    # paired FEED_SYNC_SECRET when configured. Only the backup call carries
    # either proof; REST reads keep the plain publishable-key headers.
    backup_headers = dict(headers)
    feed_secret = environ.get("FEED_SYNC_SECRET", "").strip()
    if feed_secret:
        backup_headers["x-feed-sync-secret"] = feed_secret
    oidc_token = fetch_github_oidc_token(environ, opener)
    if oidc_token:
        backup_headers["x-feed-sync-oidc"] = oidc_token

    match_params = {
        "select": MATCH_SELECT,
        "is_active": "eq.true",
        "publish_state": "eq.published",
        "is_featured": "eq.true",
        "order": "kickoff_at.asc,sort_order.asc,id.asc",
    }

    # Kickoff window (live rows always stay).
    from datetime import timedelta
    now_dt = datetime.now(UTC)
    match_params["or"] = (
        "(is_live.eq.true,and(kickoff_at.gte."
        + (now_dt - timedelta(hours=12)).isoformat()
        + ",kickoff_at.lte." + (now_dt + timedelta(days=7)).isoformat() + "))"
    )
    match_url = supabase_url + "/rest/v1/matches?" + urllib.parse.urlencode(match_params)
    # B3-43: independent fetches in parallel. B-39: counts only for
    # the window match ids (chunked), never the whole counts table.
    with ThreadPoolExecutor(max_workers=2) as pool:
        futures = {
            "data": pool.submit(get_rows, "featured matches", match_url, headers, opener),
            "backup": pool.submit(get_json, "public-feed-lines",
                                  supabase_url + "/functions/v1/public-feed-lines", backup_headers, opener),
        }
        data = futures["data"].result()
        backup_lines = futures["backup"].result()
    counts = []
    match_ids = [str(row.get("id")) for row in data
                 if isinstance(row, dict) and row.get("id")]
    for start in range(0, len(match_ids), 100):
        chunk = match_ids[start:start + 100]
        chunk_url = supabase_url + "/rest/v1/match_stream_counts?" + urllib.parse.urlencode(
            {"select": "match_id,stream_count", "order": "match_id.asc",
             "match_id": "in.(" + ",".join(chunk) + ")"})
        counts.extend(get_rows("stream counts", chunk_url, headers, opener))
    raw_backup_lines = validate_backup_lines(backup_lines)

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
        match_id = str(line.get("match_id") or "").strip()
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
        "combat schedule", supabase_url + "/rest/v1/rpc/get_viewer_combat_schedule", headers, opener
    )
    if not isinstance(combat_schedule, list):
        raise SystemExit("Combat schedule unavailable")
    # B3-43: combat rows allowlisted, never published as-is.
    # B-39: dedupe combat rows against match rows (and each other) by id.
    seen_match_ids = {str(row.get("id")) for row in safe_data if row.get("id")}
    for row in combat_schedule:
        if isinstance(row, dict):
            row_id = str(row.get("id") or "")
            if row_id and row_id in seen_match_ids:
                continue
            if row_id:
                seen_match_ids.add(row_id)
            safe_data.append({k: v for k, v in row.items() if k in COMBAT_FIELDS})

    out = argv[1] if len(argv) > 1 else "matches.json"
    if contains_private_fields(safe_data):
        raise SystemExit("Public feed contains private fields. The existing snapshot was preserved.")

    temporary_output = None
    try:
        with tempfile.NamedTemporaryFile(
            mode="w", encoding="utf-8", dir=os.path.dirname(os.path.abspath(out)), delete=False,
        ) as fh:
            temporary_output = fh.name
            json.dump(safe_data, fh, ensure_ascii=False, separators=(",", ":"))
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(temporary_output, out)
    finally:
        if temporary_output and os.path.exists(temporary_output):
            os.unlink(temporary_output)

    print(
        json.dumps(
            {
                "ok": True,
                "matches": len(safe_data),
                "updated_at": datetime.now(UTC).isoformat(),
                "output": out,
                "public_feed": "metadata-plus-safe-non-keyed-direct-backups",
                "backup_lines": sum(len(v) for v in backup_by_match.values()),
            }
        )
    )


if __name__ == "__main__":
    main()
