#!/usr/bin/env python3
"""Branch protection for main + feed ruleset (Q3-3/Q2-24): dry-run default.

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
  apply_branch_protection.py            # print both payloads (dry run)
  apply_branch_protection.py --check-contexts
      # fail if a required context no longer matches a workflow job name
      # (a renamed job would otherwise block every PR forever)
  apply_branch_protection.py --check     # GET current protection
  GH_TOKEN=<owner token> apply_branch_protection.py --apply
  GH_TOKEN=... apply_branch_protection.py --apply
"""
import argparse
import json
import os
import sys
import urllib.error
import urllib.request

REPO = "nyeinchanaung75299-eng/football-stream-app"
# Job display names = status-check contexts. `all-checks` aggregates
# quality-guards + admin/viewer; Security Scan guards is the second
# always-on PR gate. Path-scoped workflows are NOT required here:
# a required check that never triggers blocks every PR forever.
# "Security scanners" carries the blocking gitleaks/ShellCheck/ruff-E9F
# steps; without it a PR could merge while that job is red. All three
# workflows trigger on every PR to main (no path filters), so requiring
# them cannot block a PR that never triggers them.
REQUIRED_CONTEXTS = ["All checks", "Repo guards, syntax and hygiene",
                     "Security scanners"]


def feed_ruleset_payload() -> dict:
    """Ruleset for the feed branch (Q2-24): the updater channel.

    Feed is written by workflows (feed-writers concurrency group), so
    required status checks/reviews would deadlock it; block only the
    destructive operations: force-push (non-fast-forward) and deletion.
    """
    return {
        "name": "feed-updater-channel",
        "target": "branch",
        "enforcement": "active",
        "conditions": {
            "ref_name": {"include": ["refs/heads/feed"], "exclude": []}
        },
        "rules": [{"type": "deletion"}, {"type": "non_fast_forward"}],
        "bypass_actors": [],
    }


def workflow_job_names(root=None) -> set:
    """Job display names (= status-check contexts) from the workflows."""
    import re
    from pathlib import Path

    base = Path(root) if root else Path(__file__).resolve().parent.parent
    names = set()
    for path in (base / ".github/workflows").glob("*.yml"):
        for match in re.finditer(r"^    name: (.+)$", path.read_text(), re.M):
            names.add(match.group(1).strip().strip("'\""))
    return names


def missing_contexts(root=None) -> list:
    names = workflow_job_names(root)
    return [c for c in REQUIRED_CONTEXTS if c not in names]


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
    parser.add_argument("--apply", action="store_true", help="PUT main protection + POST feed ruleset (needs GH_TOKEN with Administration)")
    parser.add_argument("--check-contexts", action="store_true", help="verify required contexts match workflow job names")
    parser.add_argument("--check", action="store_true", help="GET and print current protection (needs GH_TOKEN with Administration)")
    parser.add_argument("--repo", default=REPO)
    args = parser.parse_args()
    if args.check_contexts:
        missing = missing_contexts()
        if missing:
            print(f"FAIL: required contexts not in workflows: {missing}", file=sys.stderr)
            return 1
        print(f"OK: required contexts exist: {REQUIRED_CONTEXTS}")
        return 0
    body = payload()
    if args.check:
        token = os.environ.get("GH_TOKEN", "").strip()
        if not token:
            print("GH_TOKEN is required with --check", file=sys.stderr)
            return 2
        request = urllib.request.Request(
            f"https://api.github.com/repos/{args.repo}/branches/main/protection",
            method="GET",
            headers={
                "Accept": "application/vnd.github+json",
                "Authorization": f"Bearer {token}",
                "X-GitHub-Api-Version": "2022-11-28",
            },
        )
        try:
            with urllib.request.urlopen(request, timeout=30) as response:
                current = json.load(response)
        except urllib.error.HTTPError as error:
            print(f"branch protection check: HTTP {error.code} "
                  f"({error.reason}); the token likely lacks the "
                  "Administration permission", file=sys.stderr)
            return 1
        contexts = (current.get("required_status_checks") or {}).get("contexts", [])
        print(f"required contexts now: {contexts}")
        missing = [c for c in REQUIRED_CONTEXTS if c not in contexts]
        print(f"missing required contexts: {missing}" if missing
              else "all required contexts are enforced")
        return 1 if missing else 0
    if not args.apply:
        print(json.dumps({"main_protection": body, "feed_ruleset": feed_ruleset_payload()}, indent=2))
        print(f"# dry run: PUT /repos/{args.repo}/branches/main/protection", file=sys.stderr)
        print(f"# dry run: POST /repos/{args.repo}/rulesets", file=sys.stderr)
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
    try:
        with urllib.request.urlopen(request, timeout=30) as response:
            print(f"branch protection applied: HTTP {response.status}")
    except urllib.error.HTTPError as error:
        print(f"branch protection apply failed: HTTP {error.code} "
              f"({error.reason}); the token likely lacks the "
              "Administration permission -- use an owner token or "
              "Settings -> Branches -> main", file=sys.stderr)
        return 1
    ruleset = urllib.request.Request(
        f"https://api.github.com/repos/{args.repo}/rulesets",
        data=json.dumps(feed_ruleset_payload()).encode(),
        method="POST",
        headers={
            "Accept": "application/vnd.github+json",
            "Authorization": f"Bearer {token}",
            "Content-Type": "application/json",
            "X-GitHub-Api-Version": "2022-11-28",
        },
    )
    try:
        with urllib.request.urlopen(ruleset, timeout=30) as response:
            print(f"feed ruleset applied: HTTP {response.status}")
    except urllib.error.HTTPError as error:
        # 422 usually means the ruleset already exists; surface, don't hide.
        print(f"feed ruleset not created: HTTP {error.code} (already exists?)", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
