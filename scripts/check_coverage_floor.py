#!/usr/bin/env python3
"""Q2-08/Quality-12 coverage floor (ratchet), fail-closed.

Usage:
  check_coverage_floor.py <lcov.info> <floor-percent> [label]
  check_coverage_floor.py --app <admin_app|user_app> <lcov.info>

The --app form reads the floor from scripts/coverage_floors.json so CI and
`make coverage-floor` cannot drift from the committed floors. Missing,
empty, or malformed lcov FAILS (exit 1) instead of being skipped: the
admin segfault fallback that re-runs tests without coverage must not
silently bypass the floor (wire this into the verify workflow; see
docs/QUALITY_GATES.md). Floors only ever rise; never lower one to make a
run pass -- add tests instead.
"""
import json
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
FLOORS = ROOT / "scripts" / "coverage_floors.json"


class CoverageError(Exception):
    pass


def line_coverage(lcov: pathlib.Path) -> float:
    if not lcov.is_file():
        raise CoverageError(
            f"{lcov} does not exist; coverage was not collected. "
            "Failing closed instead of skipping the floor (Q2-08)."
        )
    found = hit = 0
    for lineno, line in enumerate(
        lcov.read_text(errors="ignore").splitlines(), start=1
    ):
        for prefix in ("LF:", "LH:"):
            if line.startswith(prefix):
                try:
                    value = int(line[len(prefix):].strip())
                except ValueError:
                    raise CoverageError(
                        f"{lcov}:{lineno}: malformed {prefix} value "
                        f"{line[len(prefix):]!r}"
                    ) from None
                if prefix == "LF:":
                    found += value
                else:
                    hit += value
    if found == 0:
        raise CoverageError(
            f"No line data in {lcov}; coverage was not collected. "
            "Failing closed instead of skipping the floor (Q2-08)."
        )
    if hit > found:
        raise CoverageError(
            f"{lcov}: LH ({hit}) exceeds LF ({found}); malformed lcov."
        )
    return 100.0 * hit / found


# Q3-16: committed minimums. coverage_floors.json may raise floors
# above these as measured coverage grows, but lowering the JSON below
# a minimum fails instead of quietly weakening the gate.
MINIMUM_FLOORS = {"admin_app": 47.0, "user_app": 47.0, "nca_shared": 20.0}


def validate_floors(floors: dict) -> None:
    for app, minimum in MINIMUM_FLOORS.items():
        value = floors.get(app)
        if not isinstance(value, int | float) or value < minimum:
            raise CoverageError(
                f"coverage floor for {app} is {value!r}, below the "
                f"committed minimum {minimum}% (Q3-16); raise tests, "
                "not the other way round"
            )
        if value > 100:
            raise CoverageError(f"coverage floor for {app} exceeds 100%")


def floor_for_app(app: str) -> float:
    floors = json.loads(FLOORS.read_text())
    # Only the committed floors file is held to the minimums; tests
    # point FLOORS at synthetic fixtures with toy values.
    if FLOORS.resolve() == (ROOT / "scripts" / "coverage_floors.json").resolve():
        validate_floors(floors)
    if app not in floors:
        known = ", ".join(k for k in floors if not k.startswith("_"))
        raise CoverageError(f"Unknown app {app!r}; floors defined for: {known}")
    return float(floors[app])


def main(argv: list[str]) -> int:
    args = argv[1:]
    try:
        if args[:1] == ["--app"]:
            if len(args) != 3:
                raise CoverageError(__doc__)
            label = args[1]
            floor = floor_for_app(args[1])
            lcov = pathlib.Path(args[2])
        else:
            if len(args) < 2:
                raise CoverageError(__doc__)
            lcov, floor = pathlib.Path(args[0]), float(args[1])
            label = args[2] if len(args) > 2 else str(lcov)
        if not 0.0 <= floor <= 100.0:
            raise CoverageError(f"Floor {floor} is outside 0-100 percent.")
        pct = line_coverage(lcov)
    except (CoverageError, ValueError, OSError, json.JSONDecodeError) as error:
        print(f"FAIL: {error}")
        return 1
    print(f"{label} line coverage: {pct:.2f}% (floor {floor:.2f}%)")
    # Q-8: report branch coverage (BRF/BRH); enforce only a measured
    # committed "branch_floor", never a guessed one.
    brf = brh = 0
    for line in lcov.read_text(errors="ignore").splitlines():
        if line.startswith("BRF:"):
            brf += int(line[4:] or 0)
        elif line.startswith("BRH:"):
            brh += int(line[4:] or 0)
    if brf:
        branch_pct = 100.0 * brh / brf
        print(f"{label} branch coverage: {branch_pct:.2f}% ({brh}/{brf})")
        branch_floor = json.loads(FLOORS.read_text()).get("branch_floor")
        if branch_floor is not None and branch_pct < float(branch_floor):
            print("Below branch floor (Q-8).")
            return 1
    # Q3-16: optional per-file floors for critical files, scoped per
    # app ({"admin_app": {"lib/x.dart": pct}}) so an Admin floor never
    # fails the Viewer run (both apps have same-basename lib files).
    per_file_all = json.loads(FLOORS.read_text()).get("per_file", {})
    if per_file_all and all(isinstance(v, dict) for v in per_file_all.values()):
        per_file = per_file_all.get(label, {})
    else:
        per_file = per_file_all
    if per_file:
        per = {}
        source = None
        for line in lcov.read_text(errors="ignore").splitlines():
            if line.startswith("SF:"):
                source = line[3:]
                per[source] = [0, 0]
            elif source and line.startswith("LF:"):
                per[source][0] += int(line[3:])
            elif source and line.startswith("LH:"):
                per[source][1] += int(line[3:])
        for name, file_floor in per_file.items():
            match = [v for k, v in per.items() if k.endswith(name)]
            if not match or match[0][0] == 0:
                print(f"FAIL: per-file floor target {name} not in lcov")
                return 1
            file_pct = 100.0 * match[0][1] / match[0][0]
            print(f"{name} line coverage: {file_pct:.2f}% (floor {file_floor:.2f}%)")
            if file_pct < float(file_floor):
                return 1
    if pct < floor:
        print("Below floor. Add tests; do not lower the floor (ratchet).")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
