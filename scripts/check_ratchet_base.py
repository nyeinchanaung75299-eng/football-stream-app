#!/usr/bin/env python3
"""Ratchet-ceiling base comparison (Q2-7).

A PR must not raise a quality ceiling (or lower a coverage floor) in
the same change that would otherwise trip it. Compare the committed
ratchet/floor JSON files against the PR base SHA: ceilings may only
shrink, floors may only rise. New metrics are allowed (they start
ratcheting from their measured value); removing a metric fails.

Usage: check_ratchet_base.py <base-sha>
"""
import json
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CEILING_FILES = (
    "scripts/quality_ratchets.json",
    "scripts/ruff_baseline.json",
    "scripts/duplicate_lib_baseline.json",
    "scripts/analyzer_info_baseline.json",
    "scripts/size_budgets.json",
)
FLOOR_FILES = ("scripts/coverage_floors.json",)


def load_at(base: str, path: str) -> dict | None:
    result = subprocess.run(
        ["git", "show", f"{base}:{path}"],
        capture_output=True, text=True, cwd=ROOT, check=False,
    )
    if result.returncode != 0:
        return None
    try:
        return json.loads(result.stdout)
    except json.JSONDecodeError:
        return None


def problems(base: str) -> list[str]:
    found = []
    for path in CEILING_FILES:
        old = load_at(base, path)
        if old is None:
            continue
        new = json.loads((ROOT / path).read_text(encoding="utf-8"))
        for key, old_value in old.items():
            if key.startswith("_") or not isinstance(old_value, int | float):
                continue
            if key not in new:
                found.append(f"{path}: ceiling {key} removed (Q2-7)")
            elif isinstance(new[key], int | float) and new[key] > old_value:
                found.append(
                    f"{path}: ceiling {key} raised {old_value} -> {new[key]} "
                    "in the same PR (Q2-7); fix instances instead"
                )
    for path in FLOOR_FILES:
        old = load_at(base, path)
        if old is None:
            continue
        new = json.loads((ROOT / path).read_text(encoding="utf-8"))
        for key, old_value in old.items():
            if key.startswith("_") or not isinstance(old_value, int | float):
                continue
            if key not in new:
                found.append(f"{path}: floor {key} removed (Q2-7)")
            elif isinstance(new[key], int | float) and new[key] < old_value:
                found.append(
                    f"{path}: floor {key} lowered {old_value} -> {new[key]} "
                    "in the same PR (Q2-7)"
                )
    return found


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("Usage: check_ratchet_base.py <base-sha>")
    found = problems(sys.argv[1])
    for problem in found:
        print(f"FAIL: {problem}")
    if found:
        sys.exit(1)
    print("OK: no ratchet ceiling raised / floor lowered vs base (Q2-7).")
