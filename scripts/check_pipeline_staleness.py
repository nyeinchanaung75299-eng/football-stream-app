#!/usr/bin/env python3
"""Scheduled pipeline/drift staleness check (Q2-05/Q2-28/Q2-29).

CI/release observability was feed JSON nobody watches; a dead sync or
expired deploy secret looked like "no news". This checks, read-only:
- feed status.json age (5-minute sync must be alive);
- feed public/ci/{web,mobile}.json overall status + age;
- Vercel web bundle latest.json source_commit age vs main (no Vercel
  traffic: the bundle metadata lives on the feed branch);
- GitHub Pages viewer/admin entrypoints return 200 (Cloudflare/Pages
  origins only, never Vercel, to protect the free plan).

Exit 1 with one FAIL line per problem; the drift-check workflow turns
that into a GitHub issue. Network fetches are bounded and stubbed in
tests via check() inputs.
"""
import json
import sys
import urllib.request
from datetime import datetime, timezone

FEED_BASE = (
    "https://raw.githubusercontent.com/nyeinchanaung75299-eng/"
    "football-stream-app/feed/public"
)
PAGES_URLS = (
    "https://nyeinchanaung75299-eng.github.io/football-stream-app/",
    "https://nyeinchanaung75299-eng.github.io/football-stream-app/admin/",
)
MAX_FEED_AGE_HOURS = 2
MAX_CI_AGE_DAYS = 14
MAX_BUNDLE_AGE_DAYS = 30


def parse_time(value: str) -> datetime:
    parsed = datetime.fromisoformat(str(value).replace("Z", "+00:00"))
    return parsed if parsed.tzinfo else parsed.replace(tzinfo=timezone.utc)


def age_hours(now: datetime, value: str) -> float:
    return (now - parse_time(value)).total_seconds() / 3600


def check(documents: dict, now: datetime | None = None) -> list[str]:
    """documents: name -> parsed JSON dict or None when unavailable."""
    now = now or datetime.now(timezone.utc)
    problems: list[str] = []
    status = documents.get("status")
    if not status or "updated_at" not in status:
        problems.append("feed status.json unavailable")
    elif age_hours(now, status["updated_at"]) < -1:
        problems.append("feed status.json updated_at is in the future")
    elif age_hours(now, status["updated_at"]) > MAX_FEED_AGE_HOURS:
        problems.append(
            f"feed sync stale: status.json is "
            f"{age_hours(now, status['updated_at']):.1f}h old "
            f"(ceiling {MAX_FEED_AGE_HOURS}h)"
        )
    for name in ("web", "mobile"):
        doc = documents.get(f"ci_{name}")
        if not doc:
            problems.append(f"feed ci/{name}.json unavailable")
            continue
        if doc.get("overall") != "success":
            problems.append(
                f"last recorded {name} CI overall={doc.get('overall')!r} "
                f"for sha {str(doc.get('sha', ''))[:12]}"
            )
        updated = doc.get("updated_at")
        if not updated:
            problems.append(f"ci/{name}.json has no updated_at")
        elif age_hours(now, updated) < -1:
            problems.append(f"ci/{name}.json updated_at is in the future")
        elif age_hours(now, updated) > MAX_CI_AGE_DAYS * 24:
            problems.append(f"ci/{name}.json is older than {MAX_CI_AGE_DAYS} days")
    bundle = documents.get("web_bundle")
    if not bundle or not bundle.get("source_commit"):
        problems.append("Vercel web bundle latest.json unavailable on feed")
    else:
        bundle_time = bundle.get("updated_at") or bundle.get("built_at") or bundle.get("created_at")
        if not bundle_time:
            problems.append("Vercel web bundle latest.json has no timestamp")
        elif age_hours(now, bundle_time) < -1:
            problems.append("Vercel web bundle timestamp is in the future")
        elif age_hours(now, bundle_time) > MAX_BUNDLE_AGE_DAYS * 24:
            problems.append(f"Vercel web bundle is older than {MAX_BUNDLE_AGE_DAYS} days")
    return problems


def fetch_json(url: str) -> dict | None:
    try:
        request = urllib.request.Request(url, headers={"User-Agent": "nca-drift-check"})
        with urllib.request.urlopen(request, timeout=20) as response:
            raw = response.read(1024 * 1024 + 1)  # B3-60 bounded read
            if len(raw) > 1024 * 1024:
                print(f"warning: fetch too large {url}")
                return None
            return json.loads(raw.decode("utf-8"))
    except Exception as error:  # noqa: BLE001 - report, do not crash
        print(f"warning: fetch failed {url}: {error}")
        return None


def fetch_status(url: str) -> int:
    try:
        request = urllib.request.Request(
            url, method="HEAD", headers={"User-Agent": "nca-drift-check"}
        )
        with urllib.request.urlopen(request, timeout=20) as response:
            return response.status
    except Exception as error:  # noqa: BLE001
        print(f"warning: HEAD failed {url}: {error}")
        return 0


def main() -> int:
    documents = {
        "status": fetch_json(f"{FEED_BASE}/status.json"),
        "ci_web": fetch_json(f"{FEED_BASE}/ci/web.json"),
        "ci_mobile": fetch_json(f"{FEED_BASE}/ci/mobile.json"),
        "web_bundle": fetch_json(f"{FEED_BASE}/web-release/latest.json"),
    }
    problems = check(documents)
    for url in PAGES_URLS:
        code = fetch_status(url)
        if code != 200:
            problems.append(f"Pages entrypoint {url} returned HTTP {code or 'error'}")
    for problem in problems:
        print(f"FAIL: {problem}")
    if problems:
        return 1
    print("OK: feed sync, CI status, web bundle and Pages entrypoints are fresh.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
