#!/usr/bin/env python3
"""Stamp Flutter web entrypoints for GitHub Pages, where cache headers are fixed.

A new query parameter on index.html is not enough: mobile Safari can reuse the
old main.dart.js even when flutter_bootstrap.js has changed.
"""
from __future__ import annotations

import hashlib
import re
import sys
from pathlib import Path
from urllib.parse import quote


def stamp_flutter_web(build_dir: Path, build_id: str) -> None:
    if not re.fullmatch(r"[A-Za-z0-9_-]{1,90}", build_id):
        raise ValueError("Invalid build id")

    index = build_dir / "index.html"
    bootstrap = build_dir / "flutter_bootstrap.js"
    html = index.read_text(encoding="utf-8")
    js = bootstrap.read_text(encoding="utf-8")
    # W-47: a CI re-run reuses the run number; suffix a content hash of
    # the entrypoint so a changed bundle never reuses a cached stamp.
    main_bundle = build_dir / "main.dart.js"
    if main_bundle.exists():
        digest = hashlib.sha256(main_bundle.read_bytes()).hexdigest()[:8]
        build_id = f"{build_id}-{digest}"
    version = quote(build_id, safe="-_")

    # Stamp the bootstrap and, crucially, the dart2js entrypoint itself.
    # The latter is loaded by FlutterLoader after the HTML was parsed.
    updated_html, html_count = re.subn(
        r"""(?P<q>['"])flutter_bootstrap\.js(?P=q)""",
        lambda m: f"{m.group('q')}flutter_bootstrap.js?v={version}{m.group('q')}",
        html,
    )
    # The generated HTML can contain multiple bootstrap references (for
    # example both its normal entrypoint and an error/reload fallback).
    # Version all of them so no path can load an earlier release.
    if html_count < 1:
        raise RuntimeError(
            "No flutter_bootstrap.js reference was found in index.html"
        )

    updated_js, js_count = re.subn(
        r"""(?P<q>['"])main\.dart\.js(?P=q)""",
        lambda m: f"{m.group('q')}main.dart.js?v={version}{m.group('q')}",
        js,
    )
    # Match the preload URL to FlutterLoader's versioned entrypoint. Otherwise
    # the browser would download both an old URL and the new release bundle.
    updated_html = re.sub(
        r'''(?P<q>['"])main\.dart\.js(?P=q)''',
        lambda m: f"{m.group('q')}main.dart.js?v={version}{m.group('q')}",
        updated_html,
    )
    if js_count < 1:
        raise RuntimeError(
            "Flutter bootstrap has no main.dart.js entrypoint; "
            "review the generated loader before changing the cache strategy."
        )

    # W-47: stamp the other entry assets the shell references directly
    # (vendor player JS, CanvasKit, manifest, icons) so a release cannot
    # mix new HTML with a cached old engine/font/icon.
    def stamp_asset(match: "re.Match[str]") -> str:
        quote_char, asset = match.group("q"), match.group("asset")
        if "?v=" in asset:
            return match.group(0)
        return f"{quote_char}{asset}?v={version}{quote_char}"

    asset_pattern = re.compile(
        r"""(?P<q>['"])(?P<asset>(?:vendor|canvaskit|icons|assets)/[A-Za-z0-9_./-]+"""
        r"""\.(?:js|wasm|json|png|svg|woff2?|ttf)|manifest\.json)(?P=q)"""
    )
    updated_html, asset_count = asset_pattern.subn(stamp_asset, updated_html)
    updated_js, js_asset_count = asset_pattern.subn(stamp_asset, updated_js)

    bootstrap.write_text(updated_js, encoding="utf-8")
    index.write_text(updated_html, encoding="utf-8")
    # GitHub Pages uses the root 404.html as fallback for nested paths,
    # including admin deep links. Inject a shim into the viewer 404 that
    # sends /admin/* routes to the admin shell instead of booting the
    # viewer; the admin build's own 404 needs no shim.
    not_found = updated_html
    if build_dir.name != "admin":
        shim = (
            "<script>(function(){var p=location.pathname;"
            "var i=p.indexOf('/admin/');"
            "if(i>=0&&!/\.[a-z0-9]+$/i.test(p)){"
            "location.replace(p.slice(0,i+7)+location.search+location.hash);"
            "}})();</script>"
        )
        if "</head>" in not_found:
            not_found = not_found.replace("</head>", shim + "</head>", 1)
        elif "flutter_bootstrap.js" in not_found:
            not_found = re.sub(r"(<script[^>]*flutter_bootstrap\.js)",
                               shim + r"\1", not_found, count=1)
    (build_dir / "404.html").write_text(not_found, encoding="utf-8")
    print(
        f"Stamped {build_dir}: bootstrap script={html_count}, "
        f"compiled entrypoint refs={js_count}, assets={asset_count + js_asset_count}, build={build_id}"
    )


if __name__ == "__main__":
    if len(sys.argv) != 3:
        raise SystemExit("Usage: stamp_flutter_web_cache.py BUILD_DIR BUILD_ID")
    stamp_flutter_web(Path(sys.argv[1]), sys.argv[2])
