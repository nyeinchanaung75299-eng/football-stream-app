#!/usr/bin/env python3
"""Gate publish paths on coherent release identity (Q2-35/Q2-09).

Asserts, before anything is published:
- pubspec versions parse for both apps;
- CHANGELOG.md has an entry heading naming each version being published;
- release notes (when supplied via --notes-env) are non-empty.

Usage: check_release_notes.py [--viewer] [--admin] [--notes-env VAR]
With no app flag both apps are checked.
"""
import argparse
import os
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
APPS = {"viewer": "user_app", "admin": "admin_app"}


def pubspec_version(app_dir: str) -> str:
    text = (ROOT / app_dir / "pubspec.yaml").read_text(encoding="utf-8")
    match = re.search(r"^version:\s*(\d+\.\d+\.\d+)(?:\+\d+)?\s*$", text, re.M)
    if not match:
        raise SystemExit(f"{app_dir}/pubspec.yaml has no parseable version")
    return match.group(1)


def check(apps: list[str], notes_env: str | None, version_overrides: dict | None = None) -> list[str]:
    problems: list[str] = []
    changelog = (ROOT / "CHANGELOG.md").read_text(encoding="utf-8")
    for app in apps:
        version = (version_overrides or {}).get(app) or pubspec_version(APPS[app])
        if not re.search(rf"^## .*\b{re.escape(version)}\b", changelog, re.M):
            problems.append(
                f"CHANGELOG.md has no '## ... {version}' entry for {app}; "
                "add the release entry in the same PR that bumps pubspec"
            )
        else:
            print(f"OK: {app} {version} has a CHANGELOG entry")
            # Q2-22: the entry must be the newest for that app and
            # greater than the previous entry -- an old version's
            # changelog heading must not pass a stale publish.
            headings = re.findall(
                rf"^## .*\b{app.capitalize()}\s+(\d+\.\d+\.\d+)",
                changelog, re.M | re.I)
            def key(v): return tuple(int(x) for x in v.split("."))
            if headings and key(headings[0]) != key(version):
                problems.append(
                    f"CHANGELOG newest {app} entry is {headings[0]}, "
                    f"not publishing version {version} (Q2-22)")
            elif len(headings) > 1 and key(version) <= key(headings[1]):
                problems.append(
                    f"{app} version {version} does not increase over "
                    f"previous CHANGELOG entry {headings[1]} (Q2-22)")
    if notes_env:
        notes = os.environ.get(notes_env, "").strip()
        if len(notes) < 10:
            problems.append(f"release notes in ${notes_env} are empty/too short")
    return problems


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--viewer", action="store_true")
    parser.add_argument("--admin", action="store_true")
    parser.add_argument("--notes-env")
    parser.add_argument("--viewer-version", help="check this version instead of HEAD pubspec (Q3-25)")
    parser.add_argument("--admin-version", help="check this version instead of HEAD pubspec (Q3-25)")
    args = parser.parse_args()
    selected = [app for app in APPS if getattr(args, app)] or list(APPS)
    overrides = {app: getattr(args, f"{app}_version") for app in APPS if getattr(args, f"{app}_version")}
    found = check(selected, args.notes_env, overrides)
    for problem in found:
        print(f"FAIL: {problem}")
    sys.exit(1 if found else 0)
