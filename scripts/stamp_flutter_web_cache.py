#!/usr/bin/env python3
"""Stamp Flutter web entrypoints for GitHub Pages, where cache headers are fixed.

A new query parameter on index.html is not enough: mobile Safari can reuse the
old main.dart.js even when flutter_bootstrap.js has changed.
"""
from __future__ import annotations

import hashlib
import re
import shutil
import sys
from pathlib import Path
from urllib.parse import quote


def _minify_css(css: str) -> str:
    # W3-7: the inline player styles are ~36KB of every cold load. Strip
    # comments and redundant whitespace only: descendant-selector spaces,
    # calc() operator spaces and quoted strings are preserved.
    # W2-30: quoted strings are stashed first so a content:"/*" or a
    # font name with significant spaces survives minification intact.
    protected: list[str] = []

    def stash(match: re.Match[str]) -> str:
        protected.append(match.group(0))
        return f"\x00{len(protected) - 1}\x00"

    css = re.sub(r'"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'', stash, css)
    css = re.sub(r"/\*.*?\*/", "", css, flags=re.DOTALL)
    css = re.sub(r"\s+", " ", css)
    css = re.sub(r"\s*([{};,>])\s*", r"\1", css)
    css = re.sub(r":\s+", ":", css)
    css = re.sub(r"\s+(!important)", r"\1", css)
    css = css.replace(";}", "}")
    css = css.strip()
    for index, value in enumerate(protected):
        css = css.replace(f"\x00{index}\x00", value, 1)
    return css


def _minify_js(js: str) -> str:
    # W-7: conservative deploy-time JS minification for player.js /
    # shell.js (source stays readable): drop blank lines, full-line
    # comments and leading indentation only. Newlines are preserved,
    # so ASI, regex literals and string contents are untouched; the
    # shell/player sources carry no template literals spanning lines.
    lines = []
    for line in js.splitlines():
        stripped = line.strip()
        if not stripped or stripped.startswith("//"):
            continue
        lines.append(stripped)
    return "\n".join(lines) + "\n"


def _minify_html(html: str) -> str:
    html = re.sub(
        r"(<style\b[^>]*>)(.*?)(</style\s*>)",
        lambda m: m.group(1) + _minify_css(m.group(2)) + m.group(3),
        html,
        flags=re.IGNORECASE | re.DOTALL,
    )
    protected: list[str] = []

    def stash(match: re.Match[str]) -> str:
        protected.append(match.group(0))
        return f"\x00{len(protected) - 1}\x00"

    html = re.sub(
        r"<(script|style|pre|textarea)\b.*?</\1\s*>",
        stash,
        html,
        flags=re.IGNORECASE | re.DOTALL,
    )
    html = re.sub(r"<!--(?!\[if).*?-->", "", html, flags=re.DOTALL)
    html = re.sub(r">\s+<", "><", html)
    html = re.sub(r"\n\s*\n+", "\n", html)
    for index, block in enumerate(protected):
        html = html.replace(f"\x00{index}\x00", block, 1)
    return html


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
    def stamp_asset(match: re.Match[str]) -> str:
        quote_char, asset = match.group("q"), match.group("asset")
        if "?v=" in asset:
            return match.group(0)
        return f"{quote_char}{asset}?v={version}{quote_char}"

    asset_pattern = re.compile(
        r"""(?P<q>['"])(?P<asset>(?:vendor|canvaskit|icons|assets)/[A-Za-z0-9_./-]+"""
        r"""\.(?:js|wasm|json|png|svg|woff2?|ttf)|manifest\.json|player\.js|player\.css|shell\.js)(?P=q)"""
    )
    updated_html, asset_count = asset_pattern.subn(stamp_asset, updated_html)
    updated_js, js_asset_count = asset_pattern.subn(stamp_asset, updated_js)

    # W3-16: assets the Flutter engine loads by name from JSON manifests
    # (fonts via FontManifest, PWA icons via manifest.json) get the same
    # stamp, so a release cannot pair a new bundle with a cached old
    # font/icon. CanvasKit filenames are engine-fixed and cannot carry a
    # query, so the whole directory is renamed to canvaskit-<build>/
    # below and flutter_bootstrap.js points canvasKitBaseUrl at it:
    # build-addressed, immutable-cacheable, no mixed-version engine.
    extra_count = 0
    for relative in ("assets/FontManifest.json", "manifest.json"):
        manifest = build_dir / relative
        if not manifest.is_file():
            continue
        text = manifest.read_text(encoding="utf-8")
        stamped, count = asset_pattern.subn(stamp_asset, text)
        # FontManifest entries are bare asset keys ("assets/fonts/x.ttf")
        # already covered above; also stamp font files listed without the
        # assets/ prefix by some Flutter versions.
        stamped, font_count = re.subn(
            r'''(?P<q>['"])(?P<asset>fonts/[A-Za-z0-9_./-]+\.(?:woff2?|ttf))(?P=q)''',
            stamp_asset,
            stamped,
        )
        if count or font_count:
            manifest.write_text(stamped, encoding="utf-8")
            extra_count += count + font_count

    # W3-16: rename (not copy, so bundle size is unchanged) the engine
    # directory to its build-addressed name.
    canvaskit = build_dir / "canvaskit"
    if canvaskit.is_dir():
        target = build_dir / f"canvaskit-{version}"
        if target.exists():
            shutil.rmtree(target)
        canvaskit.rename(target)

    # W3-7: player.css is external now; minify the built copy the same
    # way inline CSS was minified (source file stays readable).
    player_css = build_dir / "player.css"
    if player_css.is_file():
        player_css.write_text(
            _minify_css(player_css.read_text(encoding="utf-8")) + "\n",
            encoding="utf-8",
        )
    # W-7: same for the player/shell scripts (built copies only).
    for script_name in ("player.js", "shell.js"):
        script = build_dir / script_name
        if script.is_file():
            script.write_text(
                _minify_js(script.read_text(encoding="utf-8")),
                encoding="utf-8",
            )

    # W3-7: deploy-time HTML minification (comments + inter-tag whitespace
    # outside script/style) so the large inline player shell costs fewer
    # bytes on every cold load. Script/style bodies are untouched.
    updated_html = _minify_html(updated_html)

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
            r"if(i>=0&&!/\.[a-z0-9]+$/i.test(p)){"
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
        f"compiled entrypoint refs={js_count}, assets={asset_count + js_asset_count + extra_count}, build={build_id}"
    )


if __name__ == "__main__":
    if len(sys.argv) != 3:
        raise SystemExit("Usage: stamp_flutter_web_cache.py BUILD_DIR BUILD_ID")
    stamp_flutter_web(Path(sys.argv[1]), sys.argv[2])
