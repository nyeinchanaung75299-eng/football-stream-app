#!/usr/bin/env python3
"""Test-wiring guard (Q3-5/Q3-18, Q-14, Q2-10).

A test counts as wired only when a *blocking executable command* runs
it: the basename/relative path must appear in a workflow run: line
whose command actually executes tests (node/flutter/python/java/bash/
make/...), not in echo/printf/grep/comment/paths text, and not inside
a continue-on-error step. Suite-wide runners count for their surface:
`flutter test` (no file args) wires that app's Dart tests, the Admin
chunk runner wires admin_app/test/** recursively, and
`unittest discover -p 'test_*.py'` wires scripts/test_*.py.
"""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
NON_EXECUTING = ("echo", "printf", "grep", "cat", "test", "[", "ls", "head", "tail", "wc", "true", ":")


def blocking_run_lines(text: str) -> list[str]:
    """Executable run: lines from steps without continue-on-error."""
    lines: list[str] = []
    step: list[str] = []

    def flush(step_lines):
        if any("continue-on-error: true" in line for line in step_lines):
            return
        in_run, run_indent = False, 0
        for line in step_lines:
            stripped = line.strip()
            if stripped.startswith("#"):
                continue
            match = re.match(r"^(\s*)-?\s*run:\s*(.*)$", line)
            if match:
                in_run, run_indent = True, len(match.group(1))
                if match.group(2) and match.group(2) not in ("|", ">", "|-", ">-"):
                    lines.append(match.group(2))
                continue
            if in_run:
                indent = len(line) - len(line.lstrip())
                if stripped and indent <= run_indent:
                    in_run = False
                elif stripped:
                    lines.append(stripped)

    for line in text.splitlines():
        if re.match(r"^\s*- (name|uses|run):", line) and step:
            flush(step)
            step = [line]
        else:
            step.append(line)
    if step:
        flush(step)
    return lines


def is_executing(line: str) -> bool:
    command = line.strip()
    # Strip leading env assignments / shell keywords.
    command = re.sub(r"^(?:[A-Za-z_][A-Za-z0-9_]*=\S+\s+)+", "", command)
    command = re.sub(r"^(?:if|then|else|elif|while|until|do|!)\s+", "", command)
    first = command.split(None, 1)[0] if command.split() else ""
    return first not in NON_EXECUTING and not first.startswith("#")


def wired_in(lines: list[str], rel: str, name: str) -> bool:
    return any(is_executing(line) and (rel in line or name in line) for line in lines)


def main() -> int:
    lines: list[str] = []
    for path in sorted((ROOT / ".github/workflows").glob("*.yml")):
        lines += blocking_run_lines(path.read_text(errors="ignore"))
    makefile = (ROOT / "Makefile").read_text(errors="ignore")
    lines += [line.strip() for line in makefile.splitlines()
              if line.startswith("\t") and not line.strip().startswith("#")]
    missing = []
    node_tests = sorted((ROOT / "scripts").glob("test_*.mjs"))
    node_tests += sorted((ROOT / "supabase/functions/_shared").glob("*.test.mjs"))
    node_tests += sorted((ROOT / "vercel").rglob("test_*.mjs"))
    for test in node_tests:
        rel = str(test.relative_to(ROOT))
        if not wired_in(lines, rel, test.name):
            missing.append(rel)
    # Q-14: Dart tests -- suite-wide flutter test / chunk runner.
    admin_suite = any("run_admin_coverage_chunks" in line and is_executing(line)
                      for line in lines)
    viewer_suite = any(re.search(r"flutter test(?!\s+\S*_test\.dart)", line)
                       and is_executing(line) for line in lines)
    for app, suite in (("admin_app", admin_suite), ("user_app", viewer_suite)):
        for test in sorted((ROOT / app / "test").rglob("*_test.dart")):
            rel = str(test.relative_to(ROOT))
            if not suite and not wired_in(lines, rel, test.name):
                missing.append(rel)
    shared_suite = viewer_suite  # nca_shared runs in admin-check job
    for test in sorted((ROOT / "packages/nca_shared/test").rglob("*_test.dart")):
        rel = str(test.relative_to(ROOT))
        if not shared_suite and not wired_in(lines, rel, test.name):
            missing.append(rel)
    # Q-14: Python tests via unittest discover; Java/shell explicit.
    python_suite = any("unittest discover" in line and "test_*.py" in line
                       and is_executing(line) for line in lines)
    for test in sorted((ROOT / "scripts").glob("test_*.py")):
        rel = str(test.relative_to(ROOT))
        if not python_suite and not wired_in(lines, rel, test.name):
            missing.append(rel)
    for pattern in ("test_*.java", "test_*.sh"):
        for test in sorted((ROOT / "scripts").glob(pattern)):
            if test.name == "test_database_security.sh":
                continue  # wired by check-database.yml run line below
            rel = str(test.relative_to(ROOT))
            if not wired_in(lines, rel, test.name):
                missing.append(rel)
    db_script = (ROOT / "scripts/test_database_security.sh").read_text(errors="ignore")
    for test in sorted((ROOT / "scripts").glob("test_*.sql")):
        if test.name not in db_script:
            missing.append(f"scripts/{test.name} (not run by test_database_security.sh)")
    if missing:
        print("Tests not wired into a blocking executable command (Q2-10/Q-14):")
        for name in missing:
            print(f"  {name}")
        return 1
    print(f"OK: {len(node_tests)} Node tests + Dart/Python/Java/shell/SQL tests wired.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
