#!/usr/bin/env python3
"""Quality-11 guard: every scripts/test_*.mjs must be referenced by a
workflow, so a new Node test can never be silently orphaned again.
Python tests are covered by the Makefile glob; .mjs tests are enumerated
per workflow, which is exactly how four of them were orphaned before.
"""
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent


def main() -> int:
    workflows = "\n".join(
        p.read_text(errors="ignore")
        for p in sorted((ROOT / ".github/workflows").glob("*.yml"))
    )
    tests = sorted((ROOT / "scripts").glob("test_*.mjs"))
    missing = [t.name for t in tests if t.name not in workflows]
    if missing:
        print("Node tests not referenced by any workflow (Quality-11):")
        for name in missing:
            print(f"  scripts/{name}")
        print("Wire each into the nearest verify workflow or delete it.")
        return 1
    print(f"OK: all {len(tests)} scripts/test_*.mjs are wired into a workflow.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
