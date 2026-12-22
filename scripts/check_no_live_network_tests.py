#!/usr/bin/env python3
"""Q2-17: Node tests must not call the live network.

scripts/test_*.mjs suites run on every PR; a bare global `fetch(` (or
http/https request) to a real upstream makes CI flaky for reasons
unrelated to the change. Tests must stub globalThis.fetch and/or call
the worker/handler in-process (`worker.fetch(...)` is fine -- that is
the code under test, with its own fetch stubbed). Live checks belong in
scripts/diagnose_*.mjs, run as one labelled non-blocking smoke, never
inside a test suite. Record/replay fixtures instead of live calls.
"""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent

# Bare fetch( not preceded by `.` (worker.fetch) or a word character,
# and not an assignment `globalThis.fetch =` / `fetch =` stub.
BARE_FETCH = re.compile(r"(?<![\w$.])fetch\s*\(|globalThis\.fetch\s*\(")
STUB_ASSIGN = re.compile(r"(?:globalThis\.)?fetch\s*=(?!=)")
LIVE_REQUEST = re.compile(
    r"\b(?:https?|net)\.(?:get|request|connect)\s*\("
    r"|\bnew\s+WebSocket\s*\(\s*['\"]wss?://"
)


STRING_LITERAL = re.compile(r"'(?:\\.|[^'\\])*'|\"(?:\\.|[^\"\\])*\"|`(?:\\.|[^`\\])*`")


def problems_in(text: str) -> list[int]:
    lines = []
    for lineno, line in enumerate(text.splitlines(), start=1):
        # Strip comments and string literals: a test title like
        # "cooldown is claimed before fetch (parallel...)" is not a call.
        code = STRING_LITERAL.sub("''", line.split("//")[0])
        if STUB_ASSIGN.search(code):
            continue
        if BARE_FETCH.search(code) or LIVE_REQUEST.search(code):
            lines.append(lineno)
    return lines


def main() -> int:
    failed = False
    # Q2-16: every Node test surface, not only scripts/test_*.mjs.
    test_paths = sorted((ROOT / "scripts").glob("test_*.mjs"))
    test_paths += sorted((ROOT / "supabase/functions/_shared").glob("*.test.mjs"))
    test_paths += sorted((ROOT / "vercel").rglob("test_*.mjs"))
    test_paths += sorted((ROOT / "cloudflare").rglob("test_*.mjs"))
    for path in test_paths:
        for lineno in problems_in(path.read_text(errors="ignore")):
            print(
                f"FAIL: {path.relative_to(ROOT)}:{lineno}: live-network call "
                "in a test suite (Q2-17). Stub globalThis.fetch or move "
                "the check to a diagnose_*.mjs smoke."
            )
            failed = True
    if not failed:
        print("OK: no live-network calls in Node test suites.")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
