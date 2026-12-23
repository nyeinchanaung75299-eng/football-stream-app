#!/usr/bin/env python3
"""Size budgets for APK/web/assets (Q2-13/W-49).

Loading speed on slow Myanmar networks is a top priority; payload creep
must fail CI, not merge silently. Ceilings live in size_budgets.json.

Usage:
  check_size_budgets.py --apk PATH [--apk PATH...]
  check_size_budgets.py --web-dir DIR
  check_size_budgets.py --assets          (icons + bundled fonts in repo)
Always prints measured sizes so ceilings can be tightened from CI logs.
"""
import argparse
import gzip
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BUDGETS = json.loads((ROOT / "scripts/size_budgets.json").read_text(encoding="utf-8"))


def check(label: str, size: int, ceiling: int) -> bool:
    status = "OK" if size <= ceiling else "FAIL"
    print(f"{status}: {label} = {size} bytes (ceiling {ceiling})")
    return size <= ceiling


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--apk", action="append", default=[])
    parser.add_argument("--web-dir")
    parser.add_argument("--assets", action="store_true")
    args = parser.parse_args()
    ok = True
    for apk in args.apk:
        path = Path(apk)
        if not path.is_file():
            print(f"FAIL: APK not found: {apk}")
            ok = False
            continue
        ok &= check(f"APK {path.name}", path.stat().st_size, BUDGETS["apk_arm64_bytes"])
    if args.web_dir:
        web = Path(args.web_dir)
        # releases/ holds APK downloads mirrored from the feed branch;
        # they are not part of the web bundle a browser loads.
        total = sum(
            p.stat().st_size
            for p in web.rglob("*")
            if p.is_file() and "releases" not in p.relative_to(web).parts
        )
        ok &= check("web bundle total", total, BUDGETS["web_bundle_bytes"])
        main_js = web / "main.dart.js"
        if main_js.is_file():
            gz = len(gzip.compress(main_js.read_bytes(), compresslevel=6))
            ok &= check("main.dart.js gzip", gz, BUDGETS["web_main_js_gzip_bytes"])
        else:
            print("FAIL: main.dart.js missing from web bundle")
            ok = False
        # W3-23: per-app initial-load budget (what a first visit downloads),
        # not just the whole-tree ceiling.
        for label, app_dir, key in (
            ("viewer initial load gzip", web, "viewer_initial_load_gzip_bytes"),
            ("admin initial load gzip", web / "admin", "admin_initial_load_gzip_bytes"),
        ):
            if not (app_dir / "main.dart.js").is_file():
                print(f"FAIL: {label}: main.dart.js missing under {app_dir}")
                ok = False
                continue
            parts = [
                app_dir / "index.html",
                app_dir / "flutter_bootstrap.js",
                app_dir / "main.dart.js",
                app_dir / "player.js",
                app_dir / "player.css",
                app_dir / "shell.js",
            ]
            # W3-16: engine dir is renamed canvaskit-<build>/ at stamp time.
            for engine_dir in sorted(app_dir.glob("canvaskit*")):
                if engine_dir.is_dir():
                    parts += sorted(engine_dir.glob("*.wasm"))
                    parts += sorted(engine_dir.glob("*.js"))
            parts += sorted(app_dir.glob("assets/**/*.ttf"))
            # Q-16: vendor player engines + manifest/icons are real
            # first-load bytes; a missing required part FAILS instead
            # of being silently skipped.
            required = [app_dir / "index.html", app_dir / "flutter_bootstrap.js",
                        app_dir / "main.dart.js"]
            if label.startswith("viewer"):
                required += [app_dir / "player.js", app_dir / "shell.js",
                             app_dir / "vendor/shaka-player.compiled.js",
                             app_dir / "vendor/mpegts.js",
                             app_dir / "manifest.json"]
                parts += [app_dir / "vendor/shaka-player.compiled.js",
                          app_dir / "vendor/mpegts.js",
                          app_dir / "manifest.json"]
                parts += sorted(app_dir.glob("icons/*.png"))
            for part in required:
                if not part.is_file():
                    print(f"FAIL: {label}: required part missing: {part}")
                    ok = False
            total_gz = sum(
                len(gzip.compress(part.read_bytes(), compresslevel=6))
                for part in parts
                if part.is_file()
            )
            ok &= check(label, total_gz, BUDGETS[key])        # Q3-10: Admin main.dart.js checked too (own ceiling; the
        # initial-load budget above bounds its full first load).
        admin_js = web / "admin" / "main.dart.js"
        if admin_js.is_file():
            gz = len(gzip.compress(admin_js.read_bytes(), compresslevel=6))
            ok &= check("admin main.dart.js gzip", gz,
                        BUDGETS.get("admin_main_js_gzip_bytes",
                                    BUDGETS["web_main_js_gzip_bytes"]))
    if args.assets:
        for pattern, ceiling in (
            ("user_app/assets/nca_icon.png", BUDGETS["icon_png_bytes"]),
            ("admin_app/assets/nca_icon.png", BUDGETS["icon_png_bytes"]),
            ("user_app/web/icons/Icon-512.png", BUDGETS["icon_png_bytes"]),
            ("admin_app/web/icons/Icon-512.png", BUDGETS["icon_png_bytes"]),
        ):
            path = ROOT / pattern
            ok &= check(pattern, path.stat().st_size, ceiling)
        # Q-16: channel-logo total budget (166 files, ~0.77MB measured).
        logos = [p for p in (ROOT / "public/channel-logos").rglob("*") if p.is_file()]
        ok &= check("public/channel-logos total",
                    sum(p.stat().st_size for p in logos),
                    BUDGETS.get("channel_logos_total_bytes", 1572864))
        for font in sorted(ROOT.glob("*_app/assets/fonts/*.ttf")):
            ok &= check(
                str(font.relative_to(ROOT)),
                font.stat().st_size,
                BUDGETS["font_ttf_bytes"],
            )
    if not (args.apk or args.web_dir or args.assets):
        parser.error("nothing to check")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
