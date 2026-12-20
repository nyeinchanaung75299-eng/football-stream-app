#!/usr/bin/env python3
"""Q2-31 docs guard: one source of truth, no broken relative links.

- A dated doc must not exist in both docs/ and docs/archive/ (the move to
  archive was half-applied and left 10 identical duplicates; edits then
  land in one copy only).
- Relative Markdown links in living docs (repo root + docs/, not the
  historical archive) must resolve to an existing path.
- Every living doc in docs/ must be linked from docs/README.md, so the
  index cannot silently omit a current guide again.
"""
import pathlib
import re
import sys
import urllib.parse

ROOT = pathlib.Path(__file__).resolve().parent.parent
LINK = re.compile(r"\[[^\]]*\]\(([^)]+)\)")


def problems(root: pathlib.Path = ROOT) -> list[str]:
    found = []
    docs = root / "docs"
    archive_names = {p.name for p in (docs / "archive").glob("*.md")}
    living = sorted(docs.glob("*.md"))
    for path in living:
        if path.name in archive_names:
            found.append(
                f"docs/{path.name} duplicates docs/archive/{path.name}; "
                "keep only the archive copy (Q2-31)."
            )
    index = docs / "README.md"
    index_text = index.read_text(errors="ignore") if index.is_file() else ""
    for path in living:
        if path.name != "README.md" and f"({path.name})" not in index_text:
            found.append(f"docs/{path.name} is not linked from docs/README.md.")
    for path in sorted(root.glob("*.md")) + living:
        for match in LINK.finditer(path.read_text(errors="ignore")):
            target = match.group(1).strip().strip("<>")
            if re.match(r"^(?:https?:|mailto:|#)", target):
                continue
            target = urllib.parse.unquote(target.split("#")[0])
            if target and not (path.parent / target).exists():
                found.append(
                    f"{path.relative_to(root)}: broken relative link "
                    f"{match.group(1)!r}"
                )
    return found


def main() -> int:
    found = problems()
    if found:
        print("Docs guard failures (Q2-31):")
        for problem in found:
            print(f"  {problem}")
        return 1
    print("OK: no duplicated archive docs, index complete, links resolve.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
