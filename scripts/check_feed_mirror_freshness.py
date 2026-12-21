#!/usr/bin/env python3
"""Validate feed mirrors before they are baked into a web deploy (W-50).

deploy-web copies matches.json/status.json/source mirrors and the release
APK+manifest from the feed branch. Previously only matches.json presence
was required, ages were never checked, and a malformed release manifest
failed with a bare KeyError. This fails with a clear message instead.

Usage: check_feed_mirror_freshness.py <web_build_dir> [--max-age-hours N]
status.json carries updated_at (sync-public-feed runs every 5 minutes);
a mirror older than the ceiling means the sync pipeline is dead and the
deploy would ship a stale "VPN-off backup" unnoticed.
"""
import argparse
import hashlib
import json
import sys
from datetime import datetime, timezone
from pathlib import Path

REQUIRED_MANIFEST_FIELDS = ("version_name", "build_number", "sha256", "size_bytes")


def parse_time(value: str) -> datetime:
    parsed = datetime.fromisoformat(value.replace("Z", "+00:00"))
    if parsed.tzinfo is None:
        parsed = parsed.replace(tzinfo=timezone.utc)
    return parsed


def check(web_dir: Path, max_age_hours: float, now: datetime | None = None) -> list[str]:
    problems: list[str] = []
    now = now or datetime.now(timezone.utc)
    matches = web_dir / "matches.json"
    if not matches.is_file():
        problems.append("matches.json mirror is missing")
    else:
        try:
            if matches.stat().st_size > 16 * 1024 * 1024:
                problems.append("matches.json mirror exceeds size budget")
                data = []
            else:
                data = json.loads(matches.read_text(encoding="utf-8"))
            if not isinstance(data, (list, dict)):
                problems.append("matches.json is not a JSON list/object")
        except (OSError, json.JSONDecodeError) as error:
            problems.append(f"matches.json is unreadable: {error}")
    status = web_dir / "status.json"
    if not status.is_file():
        problems.append("status.json mirror is missing (feed sync health unknown)")
    else:
        try:
            updated = json.loads(status.read_text(encoding="utf-8"))["updated_at"]
            age_hours = (now - parse_time(str(updated))).total_seconds() / 3600
            if age_hours > max_age_hours:
                problems.append(
                    f"feed mirror is stale: status.json updated_at is "
                    f"{age_hours:.1f}h old (ceiling {max_age_hours}h); "
                    "check sync-public-feed before deploying"
                )
            elif age_hours < -1:
                problems.append("status.json updated_at is in the future")
        except (OSError, KeyError, TypeError, ValueError) as error:
            problems.append(f"status.json has no valid updated_at: {error}")
    sources = web_dir / "sources"
    if sources.is_dir():
        for mirror in sorted(sources.glob("*.json")):
            try:
                if mirror.stat().st_size > 8 * 1024 * 1024:
                    problems.append(f"sources/{mirror.name} exceeds size budget")
                    continue
                data = json.loads(mirror.read_text(encoding="utf-8"))
                if not isinstance(data, dict) or not isinstance(data.get("matches"), list):
                    problems.append(f"sources/{mirror.name} has no matches list")
                else:
                    stamp = data.get("updated_at") or data.get("generated_at")
                    if stamp:
                        age = (now - parse_time(str(stamp))).total_seconds() / 3600
                        if age > max_age_hours or age < -1:
                            problems.append(f"sources/{mirror.name} mirror is stale/future ({age:.1f}h)")
            except (OSError, json.JSONDecodeError) as error:
                problems.append(f"sources/{mirror.name} is unreadable: {error}")
    manifest_path = web_dir / "releases/latest.json"
    apk_path = web_dir / "releases/NCA-arm64-v8a-latest.apk"
    if manifest_path.is_file() or apk_path.is_file():
        if not (manifest_path.is_file() and apk_path.is_file()):
            problems.append("release manifest/APK pair is incomplete in web bundle")
        else:
            try:
                manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
            except (OSError, json.JSONDecodeError) as error:
                problems.append(f"release manifest is unreadable: {error}")
                manifest = {}
            for field in REQUIRED_MANIFEST_FIELDS:
                if field not in manifest:
                    problems.append(f"release manifest is missing field {field!r}")
            if not isinstance(manifest.get("version_name"), str):
                problems.append("release manifest version_name is not a string")
            if not isinstance(manifest.get("build_number"), int):
                problems.append("release manifest build_number is not an integer")
            if not isinstance(manifest.get("size_bytes"), int):
                problems.append("release manifest size_bytes is not an integer")
            if not isinstance(manifest.get("sha256"), str) or len(str(manifest.get("sha256"))) != 64:
                problems.append("release manifest sha256 is not a 64-char hash")
            apk = apk_path.read_bytes()
            if manifest.get("size_bytes") != len(apk):
                problems.append("release APK size does not match updater manifest")
            if manifest.get("sha256") != hashlib.sha256(apk).hexdigest():
                problems.append("release APK hash does not match updater manifest")
    return problems


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("web_dir")
    parser.add_argument("--max-age-hours", type=float, default=24)
    args = parser.parse_args()
    found = check(Path(args.web_dir), args.max_age_hours)
    for problem in found:
        print(f"FAIL: {problem}")
    if found:
        sys.exit(1)
    print("OK: feed mirrors are fresh and the release manifest is valid.")
