#!/usr/bin/env python3
"""Ruff findings ratchet (Q3-4).

The full ruff rule set (pyproject.toml) has a large pre-existing
backlog (mostly E701/E702 one-liners in older operator scripts), so
`ruff check scripts` cannot be blocking yet. Serious rules (E9/F)
ARE blocking in Security Scan; this ratchet caps the total backlog
so it can only shrink. Lower scripts/ruff_baseline.json as findings
are fixed; at zero, make the full check blocking and delete this.
"""
import json
import pathlib
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
BASELINE = ROOT / "scripts/ruff_baseline.json"


def count_findings(ruff_output: str) -> int:
    return len(json.loads(ruff_output or "[]"))


def main() -> int:
    ceiling = json.loads(BASELINE.read_text(encoding="utf-8"))["ruff_findings"]
    result = subprocess.run(
        ["ruff", "check", "scripts", "--output-format", "json"],
        cwd=ROOT,
        capture_output=True,
        text=True,
        check=False,
    )
    try:
        count = count_findings(result.stdout)
    except (json.JSONDecodeError, TypeError):
        print(f"FAIL: could not parse ruff output: {result.stderr.strip()}")
        return 1
    print(f"ruff findings = {count} (ceiling {ceiling})")
    if count > ceiling:
        print("FAIL: ruff backlog grew; fix new findings (Q3-4 ratchet).")
        return 1
    if count < ceiling:
        print("Below ceiling: lower scripts/ruff_baseline.json.")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
