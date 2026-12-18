#!/usr/bin/env python3
"""Ratchet guards for Quality-14/15/22/35.

Each metric in scripts/quality_ratchets.json is a ceiling measured when the
guard was introduced. CI fails if a count grows; when you fix instances,
lower the ceiling in the same PR so the improvement is locked in.
"""
import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent


def count(pattern, paths):
    return sum(len(re.findall(pattern, p.read_text(errors="ignore"))) for p in paths)


def dart_files(app):
    return sorted((ROOT / app / "lib").rglob("*.dart"))


def metrics():
    https = 0
    for app in ("admin_app", "user_app"):
        for p in dart_files(app):
            if p.name in ("network_endpoints.dart", "backend_endpoint.dart"):
                continue
            https += p.read_text(errors="ignore").count("https://")
    giant = sum(
        1
        for app in ("admin_app", "user_app")
        for p in dart_files(app)
        if len(p.read_text(errors="ignore").splitlines()) > 800
    )
    return {
        "silent_catch_admin": count(r"catch \(_\)", dart_files("admin_app")),
        "silent_catch_viewer": count(r"catch \(_\)", dart_files("user_app")),
        "source_text_asserts": count(
            r"assert\.(?:match|doesNotMatch)",
            sorted((ROOT / "scripts").glob("test_*.mjs")),
        ),
        "https_literals_outside_endpoints": https,
        "giant_dart_files_over_800_lines": giant,
    }


def main() -> int:
    ceilings = json.loads((ROOT / "scripts/quality_ratchets.json").read_text())
    failed = False
    for name, value in metrics().items():
        ceiling = ceilings[name]
        status = "OK" if value <= ceiling else "FAIL"
        if value > ceiling:
            failed = True
        hint = " (lower the ceiling!)" if value < ceiling else ""
        print(f"{status}: {name} = {value} (ceiling {ceiling}){hint}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
