#!/usr/bin/env python3
"""Branch protection for main (Q3-3): exact payload, dry-run by default.

The required gate (Verify Apps `all-checks`) only blocks merges when
branch protection requires it. The repo-scoped fine-grained token
used for pushes has Contents+Workflows only; the protection API
needs Administration permission and returned 403 on 2026-12-21, so
this script is the owner-runnable path: run with a token that has
Administration (repo admin) to apply, or paste the printed payload
into Settings -> Branches -> main.

Solo-owner safe choices: no required approving reviews (the owner
cannot approve their own PR), no enforce_admins (emergency direct
fix stays possible but is visible), strict=false so a PR need not be
rebased onto every main commit before merging (CI minutes).

Usage:
  apply_branch_protection.py            # print payload (dry run)
  GH_TOKEN=... apply_branch_protection.py --apply
"""
import argparse
import json
import os
import sys
import urllib.request

REPO = "nyeinchanaung75299-eng/football-stream-app"
# Job display names = status-check contexts. `all-checks` aggregates
# quality-guards + admin/viewer; Security Scan guards is the second
# always-on PR gate. Path-scoped workflows are NOT required here:
# a required check that never triggers blocks every PR forever.
REQUIRED_CONTEXTS = ["All checks", "Repo guards, syntax and hygiene"]


def payload() -> dict:
    return {
        "required_status_checks": {"strict": False, "contexts": REQUIRED_CONTEXTS},
        "enforce_admins": False,
        "required_pull_request_reviews": None,
        "restrictions": None,
        "allow_force_pushes": False,
        "allow_deletions": False,
        "required_conversation_resolution": True,
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--apply", action="store_true", help="PUT the payload (needs GH_TOKEN with Administration)")
    parser.add_argument("--repo", default=REPO)
    args = parser.parse_args()
    body = payload()
    if not args.apply:
        print(json.dumps(body, indent=2))
        print(f"# dry run: PUT /repos/{args.repo}/branches/main/protection", file=sys.stderr)
        return 0
    token = os.environ.get("GH_TOKEN", "")
    if not token:
        print("GH_TOKEN is required with --apply", file=sys.stderr)
        return 2
    request = urllib.request.Request(
        f"https://api.github.com/repos/{args.repo}/branches/main/protection",
        data=json.dumps(body).encode(),
        method="PUT",
        headers={
            "Accept": "application/vnd.github+json",
            "Authorization": f"Bearer {token}",
            "Content-Type": "application/json",
            "X-GitHub-Api-Version": "2022-11-28",
        },
    )
    with urllib.request.urlopen(request, timeout=30) as response:
        print(f"branch protection applied: HTTP {response.status}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
