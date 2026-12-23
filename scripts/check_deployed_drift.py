#!/usr/bin/env python3
"""Deployed-vs-repo drift check (Q3-8).

drift-check.yml only proved pipelines were alive; it never compared
what is deployed with what is in the repo, so a merged fix could sit
undeployed forever. Surfaces that expose their build SHA in a health
/status JSON (sha, commit, deployed_sha, git_sha, version_sha --
top level or one level nested) are compared with the expected SHA:
a mismatch FAILS. A surface that does not expose a SHA yet only
warns (unless --require-sha), so this can land before every surface
publishes one; flip to --require-sha per surface as they do.
"""
import argparse
import json
import subprocess
import sys
import urllib.request

SHA_KEYS = ("sha", "commit", "deployed_sha", "git_sha", "version_sha", "build_sha")


def find_sha(payload: object) -> str | None:
    if isinstance(payload, dict):
        for key in SHA_KEYS:
            value = payload.get(key)
            if isinstance(value, str) and len(value) >= 7:
                return value
        for value in payload.values():
            found = find_sha(value)
            if found:
                return found
    return None


def verdict(payload: object, expected: str, require_sha: bool) -> tuple[bool, str]:
    deployed = find_sha(payload)
    if deployed is None:
        return (not require_sha), "no deployed SHA exposed yet (Q3-8)"
    if expected.startswith(deployed) or deployed.startswith(expected):
        return True, f"deployed {deployed} matches repo {expected}"
    return False, f"DRIFT: deployed {deployed} != repo {expected}"


def surface_changed_since(deployed: str, expected: str, paths: list[str]) -> bool:
    """True when commits between deployed and expected touch the surface.

    A deployed SHA behind HEAD is only drift when the surface itself
    changed since; app/docs commits must not fail the daily check.
    An unknown deployed SHA (not in repo history) counts as drift.
    """
    result = subprocess.run(
        ["git", "rev-list", "--count", f"{deployed}..{expected}", "--", *paths],
        capture_output=True,
        text=True,
        check=False,
    )
    if result.returncode != 0:
        return True
    return int(result.stdout.strip() or "0") > 0


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("url")
    parser.add_argument("--expected", required=True, help="repo commit SHA")
    parser.add_argument("--require-sha", action="store_true")
    parser.add_argument(
        "--surface-path",
        action="append",
        default=[],
        help="repo path(s) for this surface; mismatch only fails when "
        "they changed between the deployed and expected SHA",
    )
    args = parser.parse_args(argv)
    request = urllib.request.Request(
        args.url, headers={"User-Agent": "nca-drift-check"}
    )
    try:
        with urllib.request.urlopen(request, timeout=20) as response:
            payload = json.loads(response.read().decode("utf-8", "replace"))
    except (OSError, ValueError) as error:
        print(f"FAIL: {args.url}: {error}")
        return 1
    ok, message = verdict(payload, args.expected, args.require_sha)
    deployed = find_sha(payload)
    if not ok and deployed and args.surface_path:
        if not surface_changed_since(deployed, args.expected, args.surface_path):
            ok = True
            message += " (surface unchanged since deploy; not drift)"
    print(f"{'OK' if ok else 'FAIL'}: {args.url}: {message}")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
