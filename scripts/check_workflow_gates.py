#!/usr/bin/env python3
"""Meta-guard: documented CI gates must actually exist (Q2-01).

The Quality fix round landed guard scripts and docs describing gates
that no workflow invoked, so merges happened believing protection ran.
This asserts every gate named in docs/QUALITY_GATES.md is referenced by
some workflow, workflow references point at real files, and the
hygiene rules from audit2 (version-free names, pinned runners, anchored
publish tokens, retention, timeouts, SHA-pinned actions) hold.

Q3-5: markers must appear in executable run:/uses: content (a comment
or paths: entry does not count), blocking gates must not sit in a
continue-on-error step, and tag-pinned actions FAIL (all actions are
SHA-pinned since Q3-13). PR workflows need concurrency (Q3-12),
app-surface workflows must trigger on packages/** (Q3-1), and the dead
master trigger must not return (Q3-34).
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
    "check_pubspec_parity",
    "check_duplicate_lib_ratchet",
    "check_ruff_ratchet",
    "check_deployed_drift",
    "run_admin_coverage_chunks",
    "version_code.py",
    "backup_manifest_filename.py",
    "publish_admin_only.py",
    "write_mobile_ci_status.py",
)
REQUIRED_WORKFLOWS = ("security-scan.yml", "drift-check.yml")
# Gates that must be blocking: their step may not carry continue-on-error.
BLOCKING_MARKERS = ("check_test_wiring", "check_quality_ratchets", "check_coverage_floor",
                    "check_docs", "check_workflow_gates", "check_size_budgets",
                    "check_pubspec_parity", "check_duplicate_lib_ratchet",
                    "check_ruff_ratchet", "gitleaks", "shellcheck")
PACKAGES_PATH_WORKFLOWS = ("build-apks.yml", "deploy-web.yml", "verify-ios-player-ui.yml",
                           "project-source-backup.yml", "verify-customer-backup.yml")


def executable_steps(text):
    """Yield (step_text, is_continue_on_error) per workflow step."""
    steps, current = [], None
    for line in text.splitlines():
        if re.match(r"^\s*- (name|uses|run):", line):
            if current is not None:
                steps.append(current)
            current = [line]
        elif current is not None:
            current.append(line)
    if current is not None:
        steps.append(current)
    for lines in steps:
        body = "\n".join(l for l in lines if not l.strip().startswith("#"))
        yield body, "continue-on-error: true" in body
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
    # Q3-5: executable text only -- comments and paths: do not count.
    step_bodies = [body for text in files.values() for body, _ in executable_steps(text)]
    everything = ("\n".join(step_bodies) + "\n" + makefile).lower()
    if "make quality-guards" not in everything:
        found.append("no workflow calls `make quality-guards`")
    for marker in REQUIRED_GATE_MARKERS:
        if marker not in everything:
            found.append(f"documented gate {marker!r} is not in any executable workflow step")
    for text in files.values():
        for body, coe in executable_steps(text):
            if coe:
                for marker in BLOCKING_MARKERS:
                    if marker in body.lower():
                        found.append(f"blocking gate {marker!r} is in a continue-on-error step")
    for name in PACKAGES_PATH_WORKFLOWS:
        if "packages/" not in files.get(name, ""):
            found.append(f"{name}: packages/** missing from trigger paths (Q3-1)")
    verify_text = files.get("verify-apps.yml", "")
    if verify_text.count("packages/") < 2:
        found.append("Verify Apps changes-detection does not cover packages/ for both apps (Q3-1)")
    for name in REQUIRED_WORKFLOWS:
        if name not in files:
            found.append(f"required workflow {name} does not exist")
    for name in PR_TRIGGER_WORKFLOWS:
        if "pull_request:" not in files.get(name, ""):
            found.append(f"{name} has no pull_request trigger (Q2-06/W-44/T28)")
    # Required branch-protection contexts (apply_branch_protection.py)
    # must still be real job names, or enabling protection would block
    # every PR on a check that never reports (Q3-3).
    sys.path.insert(0, str(ROOT / "scripts"))
    import apply_branch_protection

    for context in apply_branch_protection.missing_contexts(ROOT):
        found.append(
            f"required status context {context!r} is not a workflow job name"
        )
    verify = files.get("verify-apps.yml", "")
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
        if "pull_request:" in text and "concurrency:" not in text:
            found.append(f"{name}: PR workflow without concurrency (Q3-12)")
        if '"master"' in text or "'master'" in text or "[master]" in text:
            found.append(f"{name}: dead master trigger (Q3-34)")
        lines = text.splitlines()
        for index, line in enumerate(lines):
            if "uses: actions/upload-artifact@" in line:
                window = "\n".join(lines[index : index + 8])
                if "retention-days:" not in window:
                    found.append(f"{name}:{index + 1}: upload-artifact without retention-days (Q2-27)")
            match = re.search(r"uses:\s*([\w.-]+/[\w.-]+)@(\S+)", line)
            if match and not re.fullmatch(r"[0-9a-f]{40}", match.group(2)):
                found.append(
                    f"{name}:{index + 1}: {match.group(1)}@{match.group(2)} "
                    "is tag-pinned; SHA-pin it (Q3-13)"
                )
        for script in sorted(set(re.findall(r"scripts/[\w./-]+\.(?:py|mjs|sh|java)", text))):
            if not (ROOT / script).is_file():
                found.append(f"{name}: references missing {script}")
        for workflow in sorted(set(re.findall(r"gh workflow run ([\w.-]+\.yml)", text))):
            if workflow not in files:
                found.append(f"{name}: dispatches missing workflow {workflow}")
        # Q3-28: local composite actions must exist in the repo.
        for action in sorted(set(re.findall(r"uses:\s*(\./[\w./-]+)", text))):
            if not (ROOT / action / "action.yml").is_file():
                found.append(f"{name}: local action {action} has no action.yml")
    # Q3-30: no job may hang longer than the release build (45m);
    # Q3-28: inline Python in workflows is ratcheted (extract to
    # scripts/ with tests instead of growing heredocs). Ceiling is
    # the 2026-12-21 count after extracting build/backup heredocs.
    inline_python = 0
    for name, text in sorted(files.items()):
        inline_python += text.count("python3 - <<") + text.count("python3 -c")
        for match in re.finditer(r"timeout-minutes:\s*(\d+)", text):
            if int(match.group(1)) > 45:
                found.append(
                    f"{name}: timeout-minutes {match.group(1)} > 45 ceiling (Q3-30)"
                )
    if inline_python > 8:
        found.append(
            f"inline Python in workflows = {inline_python} (ceiling 8, Q3-28); "
            "extract to scripts/ with a test"
        )
    # Q3-4 ratchet: non-blocking steps may only shrink. Ceiling is the
    # 2026-12-22 count (CodeQL init/analyze, full ruff, deno, ktlint,
    # dart format x2, benchmark x2); making one blocking lowers it,
    # adding a new continue-on-error anywhere (step or job level) fails.
    coe = sum(text.count("continue-on-error: true") for text in files.values())
    if coe > 9:
        found.append(
            f"continue-on-error steps = {coe} (ceiling 9, Q3-4); "
            "make a triage gate blocking instead of adding another"
        )
    # Cleanup retention for failed/unneeded runs is 1-2 days, so the
    # cleanup schedule must be daily, not weekly.
    cleanup = files.get("cleanup-workflow-runs.yml", "")
    if not re.search(r'cron:\s*"\d+ \d+ \* \* \*"', cleanup):
        found.append("cleanup-workflow-runs.yml: schedule is not daily")
    # Branch-protection contexts must be real job names, or applying
    # the payload would require a check that never reports and block
    # every merge. Job names are the `name:` lines at job indent.
    protection = (ROOT / "scripts/apply_branch_protection.py").read_text(
        encoding="utf-8")
    contexts = re.findall(r'REQUIRED_CONTEXTS = \[(.*?)\]', protection, re.S)
    wanted = re.findall(r'"([^"]+)"', contexts[0]) if contexts else []
    if not wanted:
        found.append("apply_branch_protection.py: REQUIRED_CONTEXTS not found")
    job_names = set()
    for text in files.values():
        job_names.update(re.findall(r"^    name: (.+)$", text, re.M))
    for context in wanted:
        if context not in job_names:
            found.append(
                f"branch-protection context {context!r} is not a workflow "
                "job name; it would never report"
            )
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
