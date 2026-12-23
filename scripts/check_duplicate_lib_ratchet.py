#!/usr/bin/env python3
"""Duplicate-lib ratchet (Q3-20).

packages/nca_shared exists, but both apps still carry same-basename
lib files (endpoint/route-policy/theme/...). Some are deliberate
app-specific variants; the count of *diverged* duplicates may only
shrink as code moves into nca_shared. Identical files should be
re-exports of the shared implementation, not copies.
"""
import json
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
BASELINE = ROOT / "scripts/duplicate_lib_baseline.json"


def diverged_duplicates(root: pathlib.Path = ROOT) -> list[str]:
    def by_name(app: str) -> dict[str, pathlib.Path]:
        return {p.name: p for p in (root / app / "lib").rglob("*.dart")}

    admin, viewer = by_name("admin_app"), by_name("user_app")
    # Q-10: main/channels_page are app entry/screen files, not
    # shared-module candidates; counting them inflated the ceiling.
    excluded = {"main.dart", "channels_page.dart"}
    return sorted(
        name
        for name in set(admin) & set(viewer) - excluded
        if admin[name].read_bytes() != viewer[name].read_bytes()
    )


def main() -> int:
    ceiling = json.loads(BASELINE.read_text(encoding="utf-8"))[
        "diverged_duplicate_lib_files"
    ]
    diverged = diverged_duplicates()
    print(
        f"diverged duplicate lib files = {len(diverged)} (ceiling {ceiling}): "
        + ", ".join(diverged)
    )
    if len(diverged) > ceiling:
        print(
            "FAIL: new diverged duplicate; put shared code in "
            "packages/nca_shared instead of copying it per app (Q3-20)."
        )
        return 1
    if len(diverged) < ceiling:
        print("Below ceiling: lower scripts/duplicate_lib_baseline.json.")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
