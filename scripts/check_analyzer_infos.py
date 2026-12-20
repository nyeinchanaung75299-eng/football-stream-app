#!/usr/bin/env python3
"""Analyzer info-count ratchet (V45/A-78/Q2-16).

CI runs `flutter analyze --no-fatal-infos`, so info lints could grow
unbounded. This counts INFO diagnostics from `dart analyze
--format=machine` output (stdin or file) and compares with the ceiling
in analyzer_info_baseline.json. A null ceiling means "not yet measured":
the count is printed as a warning and the step passes, so the first CI
run establishes the baseline without a false-red guess. Once ceilings
are set they may only shrink; at zero, drop --no-fatal-infos.

Usage: dart analyze --format=machine | check_analyzer_infos.py admin_app
"""
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def count_infos(machine_output: str) -> int:
    return sum(
        1 for line in machine_output.splitlines() if line.startswith("INFO|")
    )


def main() -> int:
    if len(sys.argv) != 2 or sys.argv[1] not in ("admin_app", "user_app"):
        raise SystemExit("Usage: check_analyzer_infos.py admin_app|user_app < machine-output")
    app = sys.argv[1]
    count = count_infos(sys.stdin.read())
    baseline = json.loads(
        (ROOT / "scripts/analyzer_info_baseline.json").read_text(encoding="utf-8")
    )
    ceiling = baseline.get(app)
    if ceiling is None:
        print(
            f"::warning::{app} analyzer infos = {count}; baseline not set yet. "
            f"Set scripts/analyzer_info_baseline.json {app} to {count} in the "
            "follow-up PR to arm the ratchet (V45)."
        )
        return 0
    if count > ceiling:
        print(f"FAIL: {app} analyzer infos = {count} (ceiling {ceiling})")
        return 1
    print(f"OK: {app} analyzer infos = {count} (ceiling {ceiling})")
    if count < ceiling:
        print(f"::notice::Lower the {app} ceiling to {count} in this PR.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
