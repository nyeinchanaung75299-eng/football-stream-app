#!/usr/bin/env python3
"""Throttled feed heartbeat writer (Q3-7/Q3-28).

Extracted from sync-public-feed.yml inline Python. status.json /
source-status.json timestamps are heartbeats with consumer windows
(drift check 2h, viewer source freshness ~15min), so rewriting them
every 5 minutes created a feed commit even when nothing changed.
Now: status.json refreshes only when >45min old; a source entry
refreshes only when its ok flag flips or its timestamp is >10min old.
Meaningful changes still write immediately.
Usage: feed_status.py <public_dir> <success_dir>
"""
import json
import sys
from datetime import UTC, datetime
from pathlib import Path

SOURCES = ("soco", "yyzb", "fawa", "cola")


def parse(value):
    try:
        parsed = datetime.fromisoformat(str(value).replace("Z", "+00:00"))
        return parsed if parsed.tzinfo else parsed.replace(tzinfo=UTC)
    except (TypeError, ValueError):
        return None


def stale(value, now, minutes):
    parsed = parse(value)
    if parsed is None:
        return True
    age = (now - parsed).total_seconds()
    # B2-33: future/invalid heartbeat is stale, not fresh forever.
    return age < -300 or age > minutes * 60


def update(public: Path, success_dir: Path, now=None) -> list[str]:
    now = now or datetime.now(UTC)
    written = []
    status_path = public / "status.json"
    try:
        status = json.loads(status_path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        status = {}
    if status.get("ok") is not True or stale(status.get("updated_at"), now, 45):
        status_path.write_text(
            json.dumps({"ok": True, "updated_at": now.isoformat()}, separators=(",", ":")),
            encoding="utf-8",
        )
        written.append("status.json")
    health_path = public / "source-status.json"
    try:
        health = json.loads(health_path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        health = {"sources": {}}
    changed = False
    for source in SOURCES:
        entry = health.setdefault("sources", {}).setdefault(source, {})
        success = success_dir / f"{source}.success"
        ok = success.is_file()
        if entry.get("last_attempt_ok") is not ok:
            entry["last_attempt_ok"] = ok
            changed = True
        if ok:
            stamp = success.read_text().strip()
            if stale(entry.get("last_successful_update_at"), now, 10):
                entry["last_successful_update_at"] = stamp
                changed = True
    if changed or stale(health.get("updated_at"), now, 45):
        health["updated_at"] = now.isoformat()
        health_path.write_text(json.dumps(health, separators=(",", ":")), encoding="utf-8")
        written.append("source-status.json")
    return written


if __name__ == "__main__":
    print("wrote:", ", ".join(update(Path(sys.argv[1]), Path(sys.argv[2]))) or "nothing (heartbeat fresh)")
