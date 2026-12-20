#!/usr/bin/env python3
"""Meta-guard: documented CI gates must actually exist (Q2-01).

The Quality fix round landed guard scripts and docs describing gates
that no workflow invoked, so merges happened believing protection ran.
This asserts every gate named in docs/QUALITY_GATES.md is referenced by
some workflow, workflow references point at real files, and the
hygiene rules from audit2 (version-free names, pinned runners, anchored
publish tokens, retention, timeouts, SHA-pinned actions) hold.

Tag-pinned actions are listed as warnings, not failures: repo policy
(docs/QUALITY_GATES.md) is version-tag first, SHA-pin via Dependabot.
"""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
WORKFLOWS = ROOT / ".github/workflows"

REQUIRED_GATE_MARKERS = (
    "check_test_wiring",
    "check_quality_ratchets",
    "check_coverage_floor",
    "check_docs",
    "check_test_support_parity",
    "check_no_live_network_tests",
    "check_workflow_gates",
    "check_localisation",
    "check_size_budgets",
    "check_analyzer_infos",
    "dart format",
    "gitleaks",
    "codeql",
    "shellcheck",
    "ruff",
    "deno check",
    "test_backend_hardening",
    "test_web_workers",
    "test_telegram_audit2",
)
REQUIRED_WORKFLOWS = ("security-scan.yml", "drift-check.yml")
PR_TRIGGER_WORKFLOWS = (
    "deploy-web.yml",
    "deploy-cloudflare-public-api.yml",
    "build-apks.yml",
    "verify-nca-telegram.yml",
)


def problems() -> tuple[list[str], list[str]]:
    found: list[str] = []
    warnings: list[str] = []
    files = {p.name: p.read_text(encoding="utf-8") for p in WORKFLOWS.glob("*.yml")}
    # Guards invoked through `make quality-guards` count as wired when a
    # workflow calls that target (Q2-34 local/CI parity).
    makefile = (ROOT / "Makefile").read_text(encoding="utf-8")
    everything = ("\n".join(files.values()) + "\n" + makefile).lower()
    if "make quality-guards" not in everything:
        found.append("no workflow calls `make quality-guards`")
    for marker in REQUIRED_GATE_MARKERS:
        if marker not in everything:
            found.append(f"documented gate {marker!r} is not referenced by any workflow")
    for name in REQUIRED_WORKFLOWS:
        if name not in files:
            found.append(f"required workflow {name} does not exist")
    for name in PR_TRIGGER_WORKFLOWS:
        if "pull_request:" not in files.get(name, ""):
            found.append(f"{name} has no pull_request trigger (Q2-06/W-44/T28)")
    verify = files.get("verify-admin-stream-detector.yml", "")
    if "name: Verify Apps" not in verify:
        found.append("PR gate workflow is not named 'Verify Apps' (Q2-30)")
    if "all-checks:" not in verify:
        found.append("Verify Apps has no all-checks aggregator job (Q2-06)")
    for name, text in sorted(files.items()):
        if "V9.8" in text:
            found.append(f"{name}: stale V9.8 version in workflow/artifact name (Q2-09)")
        if "ubuntu-latest" in text:
            found.append(f"{name}: unpinned ubuntu-latest runner (Q2-26)")
        if "contains(github.event.head_commit.message" in text:
            found.append(
                f"{name}: unanchored magic-string publish/skip token (Q2-06); "
                "anchor to subject start or use dispatch/labels"
            )
        if "contains(github.event.pull_request.title" in text:
            found.append(f"{name}: PR-title magic string decides CI (Q2-06); use a label")
        if "permissions:" not in text:
            found.append(f"{name}: no explicit permissions block")
        if "timeout-minutes:" not in text:
            found.append(f"{name}: no job timeout (Q2-27)")
        lines = text.splitlines()
        for index, line in enumerate(lines):
            if "uses: actions/upload-artifact@" in line:
                window = "\n".join(lines[index : index + 8])
                if "retention-days:" not in window:
                    found.append(f"{name}:{index + 1}: upload-artifact without retention-days (Q2-27)")
            match = re.search(r"uses:\s*([\w.-]+/[\w.-]+)@(\S+)", line)
            if match and not re.fullmatch(r"[0-9a-f]{40}", match.group(2)):
                warnings.append(
                    f"{name}:{index + 1}: {match.group(1)}@{match.group(2)} "
                    "is tag-pinned; SHA-pin via Dependabot"
                )
        for script in sorted(set(re.findall(r"scripts/[\w./-]+\.(?:py|mjs|sh|java)", text))):
            if not (ROOT / script).is_file():
                found.append(f"{name}: references missing {script}")
        for workflow in sorted(set(re.findall(r"gh workflow run ([\w.-]+\.yml)", text))):
            if workflow not in files:
                found.append(f"{name}: dispatches missing workflow {workflow}")
    return found, warnings


if __name__ == "__main__":
    found, warnings = problems()
    for warning in warnings:
        print(f"::warning::{warning}")
    for problem in found:
        print(f"FAIL: {problem}")
    if found:
        sys.exit(1)
    print("OK: documented CI gates exist and workflow hygiene holds.")
