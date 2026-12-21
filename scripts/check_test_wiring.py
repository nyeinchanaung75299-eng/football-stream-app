#!/usr/bin/env python3
"""Test-wiring guard (Q3-5/Q3-18): a test counts as wired only when it
appears in a workflow run:/uses: line (not paths:/comments), SQL tests
only when test_database_security.sh executes them. Covers scripts
test_*.mjs, supabase _shared *.test.mjs, vercel test_*.mjs, SQL tests.
"""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent


def run_lines(text: str) -> str:
    """Executable workflow text: run blocks and uses lines, no comments/paths."""
    out, in_run, run_indent = [], False, 0
    for line in text.splitlines():
        stripped = line.strip()
        if stripped.startswith("#"):
            continue
        m = re.match(r"^(\s*)-?\s*run:\s*(.*)$", line)
        if m:
            in_run, run_indent = True, len(m.group(1))
            out.append(m.group(2))
            continue
        if re.match(r"^\s*-?\s*uses:", line):
            out.append(stripped)
            in_run = False
            continue
        if in_run:
            indent = len(line) - len(line.lstrip())
            if stripped and indent <= run_indent:
                in_run = False
            else:
                out.append(line)
    return "\n".join(out)


def main() -> int:
    workflows = "\n".join(
        run_lines(p.read_text(errors="ignore"))
        for p in sorted((ROOT / ".github/workflows").glob("*.yml"))
    )
    missing = []
    node_tests = sorted((ROOT / "scripts").glob("test_*.mjs"))
    node_tests += sorted((ROOT / "supabase/functions/_shared").glob("*.test.mjs"))
    node_tests += sorted((ROOT / "vercel/network-backup").glob("test_*.mjs"))
    for test in node_tests:
        rel = str(test.relative_to(ROOT))
        if rel not in workflows and test.name not in workflows:
            missing.append(rel)
    db_script = (ROOT / "scripts/test_database_security.sh").read_text(errors="ignore")
    for test in sorted((ROOT / "scripts").glob("test_*.sql")):
        if test.name not in db_script:
            missing.append(f"scripts/{test.name} (not run by test_database_security.sh)")
    if missing:
        print("Tests not wired into an executable workflow step (Q3-18):")
        for name in missing:
            print(f"  {name}")
        return 1
    print(f"OK: {len(node_tests)} Node tests + SQL tests wired into run steps.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
