#!/usr/bin/env python3
"""Quality-12 coverage floor (ratchet).

Usage: check_coverage_floor.py <lcov.info> <floor-percent> [label]
Fails when line coverage is below the floor. Floors live in
scripts/coverage_floors.json, start deliberately low, and must only ever
be raised (ratchet) as tests are added -- never lowered to make CI pass.
"""
import pathlib
import sys


def line_coverage(lcov: pathlib.Path) -> float:
    found = hit = 0
    for line in lcov.read_text(errors="ignore").splitlines():
        if line.startswith("LF:"):
            found += int(line[3:] or 0)
        elif line.startswith("LH:"):
            hit += int(line[3:] or 0)
    if found == 0:
        raise SystemExit(f"No line data in {lcov}; coverage was not collected.")
    return 100.0 * hit / found


def main() -> int:
    if len(sys.argv) < 3:
        raise SystemExit(__doc__)
    lcov, floor = pathlib.Path(sys.argv[1]), float(sys.argv[2])
    label = sys.argv[3] if len(sys.argv) > 3 else str(lcov)
    pct = line_coverage(lcov)
    print(f"{label} line coverage: {pct:.2f}% (floor {floor:.2f}%)")
    if pct < floor:
        print("Below floor. Add tests; do not lower the floor (ratchet).")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
