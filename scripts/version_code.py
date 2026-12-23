#!/usr/bin/env python3
"""Single source for the shared Admin/Viewer versionCode formula (Q3-36).

Historic installed builds reached 32748. Both apps use
``42000 + GITHUB_RUN_NUMBER`` (Q3-10: base raised from 40000 to
compensate the +2000 arm64 split-ABI offset so codes never go
backwards). The signing gate still checks the actual APK versionCode
against the published feed before publishing.

Usage: version_code.py <github-run-number> [--last-published N]
Q-21: result is max(BASE+run, last+1) so a recreated workflow (run
number reset) cannot go backwards. Recovery: bump BASE in THIS file
(scripts/version_code.py), not build-apks.yml.
"""
import sys

BASE = 42000
HISTORIC_MAX = 32748


def build_number(run_number: int, last_published: int = 0) -> int:
    if run_number < 1:
        raise ValueError("run number must be positive")
    if last_published < 0:
        raise ValueError('last published versionCode must not be negative')
    value = max(BASE + run_number, last_published + 1)
    if value <= HISTORIC_MAX:  # pragma: no cover - BASE guard
        raise ValueError("build number would go backwards")
    return value


if __name__ == "__main__":
    args = sys.argv[1:]
    last = 0
    if "--last-published" in args:
        i = args.index("--last-published")
        last = int(args[i + 1])
        del args[i:i + 2]
    if len(args) != 1:
        raise SystemExit("Usage: version_code.py <github-run-number> [--last-published N]")
    print(build_number(int(args[0]), last))
