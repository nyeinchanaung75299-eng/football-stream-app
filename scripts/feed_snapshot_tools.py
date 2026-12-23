#!/usr/bin/env python3
"""Q-13: feed snapshot validation/repair, extracted from workflow heredocs.

Subcommands (all take the source name as argv[2]):
  validate-source <source> [dir]  validate /tmp/source-feeds/<source>.json.tmp,
                                  prune >4h-stale rows, write <source>.json
                                  and <source>.success (acquisition time)
  repair-mirror <source> [dir]    repair public/sources/<source>.json in place
  check-catalog <path>            assert a channels catalog payload is usable
"""
import json
import sys
from datetime import datetime, timezone
from pathlib import Path


def _fresh_rows(rows, now):
    fresh = []
    for row in rows:
        if not isinstance(row, dict):
            continue
        raw_time = row.get("match_time")
        if raw_time:
            try:
                kickoff = datetime.fromisoformat(str(raw_time).replace("Z", "+00:00"))
                if kickoff.tzinfo is None:
                    kickoff = kickoff.replace(tzinfo=timezone.utc)
                if (now - kickoff.astimezone(timezone.utc)).total_seconds() > 4 * 3600:
                    continue
            except (TypeError, ValueError):
                pass
        fresh.append(row)
    return fresh


def validate_source(source, base=Path("/tmp/source-feeds"), now=None):
    now = now or datetime.now(timezone.utc)
    data = json.loads((base / f"{source}.json.tmp").read_text(encoding="utf-8"))
    if not isinstance(data, dict):
        raise SystemExit(f"{source}: invalid source payload")
    if data.get("ok") is False:
        raise SystemExit(f"{source}: source is unavailable")
    rows = data.get("matches")
    if not isinstance(rows, list):
        raise SystemExit(f"{source}: invalid matches payload")
    # Keep no-timestamp rows; never publish a match >4h after kickoff.
    data["matches"] = _fresh_rows(rows, now)
    # A cached upstream catalog retains its real acquisition time;
    # fetching it again must not extend the mirror's freshness window.
    acquired_at = now
    if source == "soco":
        acquired_at = datetime.fromisoformat(
            str(data.get("generated_at", "")).replace("Z", "+00:00"))
        if acquired_at.tzinfo is None:
            raise ValueError("Soco acquisition timestamp has no timezone")
        acquired_at = acquired_at.astimezone(timezone.utc)
        age = (now - acquired_at).total_seconds()
        if age < -60 or age > 15 * 60:
            raise ValueError("Soco acquisition timestamp is stale")
    # Volatile timestamps live in source-status.json, outside the catalog,
    # so timestamp-only refreshes do not rebuild the Web bundle.
    data.pop("generated_at", None)
    (base / f"{source}.json").write_text(
        json.dumps(data, ensure_ascii=False, separators=(",", ":")),
        encoding="utf-8")
    (base / f"{source}.success").write_text(acquired_at.isoformat())
    print(f"{source} mirror matches: {len(data['matches'])}")
    return data


def repair_mirror(source, base=Path("public/sources"), feed_dir=Path("/tmp/source-feeds"),
                  now=None):
    now = now or datetime.now(timezone.utc)
    path = base / f"{source}.json"
    valid, data = False, None
    if path.is_file() and path.stat().st_size > 0:
        try:
            data = json.loads(path.read_text(encoding="utf-8"))
            valid = isinstance(data, dict) and isinstance(data.get("matches"), list)
        except (OSError, UnicodeDecodeError, json.JSONDecodeError):
            valid = False
    if not valid:
        # Never invent a successful empty match list during an outage.
        data = {"ok": False, "source": source,
                "matches": [], "error": "snapshot_unavailable"}
        path.write_text(json.dumps(data, ensure_ascii=False, separators=(",", ":")),
                        encoding="utf-8")
        print(f"{source}: repaired invalid/missing mirror with an empty valid list")
        return data
    # A fallback snapshot must not revive long-finished Soco matches.
    if (source == "soco" and not data.get("matches")
            and (feed_dir / "soco.unavailable").exists()):
        data["ok"] = False
        data["error"] = "snapshot_unavailable"
        path.write_text(json.dumps(data, ensure_ascii=False, separators=(",", ":")),
                        encoding="utf-8")
    rows = data["matches"]
    fresh = _fresh_rows(rows, now)
    if len(fresh) != len(rows):
        data["matches"] = fresh
        path.write_text(json.dumps(data, ensure_ascii=False, separators=(",", ":")),
                        encoding="utf-8")
        print(f"{source}: pruned {len(rows) - len(fresh)} stale mirror matches")
    return data


def check_catalog(path):
    payload = json.loads(Path(path).read_text(encoding="utf-8"))
    assert payload.get("ok") and payload.get("channels") and all(
        "epg_source" in c for c in payload["channels"])
    return payload


if __name__ == "__main__":
    cmd, arg = sys.argv[1], sys.argv[2]
    if cmd == "validate-source":
        validate_source(arg, Path(sys.argv[3]) if len(sys.argv) > 3 else Path("/tmp/source-feeds"))
    elif cmd == "repair-mirror":
        repair_mirror(arg)
    elif cmd == "check-catalog":
        check_catalog(arg)
    else:
        raise SystemExit(f"unknown subcommand {cmd}")
