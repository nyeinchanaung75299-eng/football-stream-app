#!/usr/bin/env python3
"""Q2-31 docs guard: one source of truth, no broken relative links.

- A dated doc must not exist in both docs/ and docs/archive/ (the move to
  archive was half-applied and left 10 identical duplicates; edits then
  land in one copy only).
- Relative Markdown links in living docs (repo root + docs/, not the
  historical archive) must resolve to an existing path.
- Every living doc in docs/ must be linked from docs/README.md, so the
  index cannot silently omit a current guide again.
- Q3-21: #anchor links (same-file and cross-file) must resolve to a
  real heading, GitHub slug rules.
"""
import pathlib
import re
import sys
import urllib.parse

ROOT = pathlib.Path(__file__).resolve().parent.parent
LINK = re.compile(r"\[[^\]]*\]\(([^)]+)\)")
HEADING = re.compile(r"^#{1,6}\s+(.*)$", re.M)


def slug(heading: str) -> str:
    text = re.sub(r"[^\w\s-]", "", heading.strip().lower())
    return re.sub(r"\s+", "-", text)


def anchors(path: pathlib.Path) -> set[str]:
    return {slug(h) for h in HEADING.findall(path.read_text(errors="ignore"))}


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
    extra = []
    for sub in ("admin_app", "user_app", "cloudflare", "vercel", "tools", "packages"):
        extra += sorted((root / sub).rglob("README.md")) if (root / sub).is_dir() else []
        extra += sorted((root / sub).glob("*.md")) if (root / sub).is_dir() else []
    anchor_cache: dict[pathlib.Path, set[str]] = {}
    for path in sorted(set(sorted(root.glob("*.md")) + living + extra)):
        for match in LINK.finditer(path.read_text(errors="ignore")):
            target = match.group(1).strip().strip("<>")
            if re.match(r"^(?:https?:|mailto:)", target):
                continue
            file_part, _, anchor = target.partition("#")
            file_part = urllib.parse.unquote(file_part)
            dest = path if not file_part else path.parent / file_part
            if file_part and not dest.exists():
                found.append(
                    f"{path.relative_to(root)}: broken relative link "
                    f"{match.group(1)!r}"
                )
                continue
            if anchor and dest.is_file() and dest.suffix == ".md":
                if dest not in anchor_cache:
                    anchor_cache[dest] = anchors(dest)
                if urllib.parse.unquote(anchor).lower() not in anchor_cache[dest]:
                    found.append(
                        f"{path.relative_to(root)}: broken anchor "
                        f"{match.group(1)!r} (Q3-21)"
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
