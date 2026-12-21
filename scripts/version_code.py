#!/usr/bin/env python3
"""Single source for the shared Admin/Viewer versionCode formula (Q3-36).

Historic installed builds reached 32748. Both apps use
``42000 + GITHUB_RUN_NUMBER`` (Q3-10: base raised from 40000 to
compensate the +2000 arm64 split-ABI offset so codes never go
backwards). The signing gate still checks the actual APK versionCode
against the published feed before publishing.

Usage: version_code.py <github-run-number>  -> prints the build number
"""
import sys

BASE = 42000
HISTORIC_MAX = 32748


def build_number(run_number: int) -> int:
    if run_number < 1:
        raise ValueError("run number must be positive")
    value = BASE + run_number
    if value <= HISTORIC_MAX:  # pragma: no cover - BASE guard
        raise ValueError("build number would go backwards")
    return value


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("Usage: version_code.py <github-run-number>")
    print(build_number(int(sys.argv[1])))
