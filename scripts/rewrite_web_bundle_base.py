#!/usr/bin/env python3
"""Rewrite base hrefs in the Vercel web bundle (W-48).

The Pages build is rooted at /football-stream-app/ (+ /admin/); the
Vercel bundle is rooted at / (+ /admin/). The old inline sed rewrote
only index.html and admin/index.html, so 404.html/admin/404.html nested
routes loaded assets from the Pages path. This rewrites every HTML
entry file and verifies no Pages base remains.

Usage: rewrite_web_bundle_base.py <bundle_dir>
"""
import sys
from pathlib import Path

REWRITES = (
    ('<base href="/football-stream-app/admin/">', '<base href="/admin/">'),
    ('<base href="/football-stream-app/">', '<base href="/">'),
)


def rewrite(bundle_dir: Path) -> list[str]:
    changed: list[str] = []
    for html in sorted(bundle_dir.rglob("*.html")):
        text = html.read_text(encoding="utf-8", errors="ignore")
        updated = text
        for old, new in REWRITES:
            updated = updated.replace(old, new)
        if "/football-stream-app/" in updated and 'base href="/football-stream-app' in updated:
            raise SystemExit(f"{html}: Pages base href survived rewrite")
        if updated != text:
            html.write_text(updated, encoding="utf-8")
            changed.append(str(html.relative_to(bundle_dir)))
    for required, base in (("index.html", '<base href="/">'),
                           ("admin/index.html", '<base href="/admin/">')):
        entry = bundle_dir / required
        if not entry.is_file() or base not in entry.read_text(
            encoding="utf-8", errors="ignore"
        ):
            raise SystemExit(f"{required}: expected {base} after rewrite")
    return changed


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("Usage: rewrite_web_bundle_base.py <bundle_dir>")
    for name in rewrite(Path(sys.argv[1])):
        print(f"rewrote base href in {name}")
