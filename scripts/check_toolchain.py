#!/usr/bin/env python3
"""Q2-34: local toolchain version check (Makefile parity with CI).

Usage: check_toolchain.py [node|python|flutter|docker|deno|ruff ...]
With no arguments, checks node+python+flutter+docker (what `make test`
needs). Versions mirror CI pins: Node 24.22.3, Python 3.12 (pyproject
targets py311, so >=3.11 is accepted), Flutter 3.50.3. A missing or
too-old tool fails here with a clear message instead of failing
mid-suite with an unrelated-looking error ("passes locally, fails CI").
"""
import re
import shutil
import subprocess
import sys

# name -> (command, version args, minimum (major, minor), CI pin note)
TOOLS = {
    "node": ("node", ["--version"], (22, 0), "CI pins 24.22.3"),
    "python": ("python3", ["--version"], (3, 11), "CI pins 3.12; pyproject py311"),
    "flutter": ("flutter", ["--version"], (0, 0), "CI pins 3.50.3"),
    "docker": (
        "docker",
        ["--version"],
        (0, 0),
        "DB tests; postgres image pinned in test_database_security.sh",
    ),
    "deno": ("deno", ["--version"], (0, 0), "Edge Function typecheck"),
    "ruff": ("ruff", ["--version"], (0, 0), "Python lint (pyproject.toml)"),
}


def parse_version(output: str) -> tuple[int, ...] | None:
    match = re.search(r"(\d+)\.(\d+)(?:\.(\d+))?", output)
    if not match:
        return None
    return tuple(int(part) for part in match.groups() if part is not None)


def check(name: str) -> bool:
    command, args, minimum, note = TOOLS[name]
    path = shutil.which(command)
    if path is None:
        print(f"FAIL: {name} not found on PATH ({note}).")
        return False
    try:
        result = subprocess.run(
            [path, *args], capture_output=True, text=True, timeout=30
        )
    except (OSError, subprocess.TimeoutExpired) as error:
        print(f"FAIL: {name} --version failed: {error} ({note}).")
        return False
    version = parse_version(result.stdout + result.stderr)
    if version is None:
        print(f"FAIL: could not parse {name} version ({note}).")
        return False
    shown = ".".join(str(part) for part in version)
    if version[:2] < minimum:
        need = ".".join(str(part) for part in minimum)
        print(f"FAIL: {name} {shown} is older than {need} ({note}).")
        return False
    print(f"OK: {name} {shown} ({note}).")
    return True


def main(argv: list[str]) -> int:
    names = argv[1:] or ["node", "python", "flutter", "docker"]
    unknown = [name for name in names if name not in TOOLS]
    if unknown:
        print(f"Unknown tool(s): {', '.join(unknown)}; known: {', '.join(TOOLS)}")
        return 2
    return 0 if all(check(name) for name in names) else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
