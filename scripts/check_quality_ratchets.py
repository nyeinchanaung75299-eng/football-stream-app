#!/usr/bin/env python3
"""Ratchet guards for Quality-14/15/22/35 (Q2-19).

Each metric in scripts/quality_ratchets.json is a ceiling measured when the
guard was introduced. CI fails if a count grows; when you fix instances,
lower the ceiling in the same PR so the improvement is locked in.

Q2-19: `source_text_asserts` counts only asserts on file *contents* --
variables assigned from readFileSync/readFile/a local read() helper, or
derived from such a variable (.match/.slice/.replace/...). The previous
metric counted every assert.match/doesNotMatch, including 76 behaviour
asserts on HTTP responses, captions, URLs and error messages, so writing
a good behaviour test could trip the ratchet while a source-text assert
hidden behind assert.ok(...includes(...)) could not. Behaviour asserts
are now free to grow; source-text asserts still may only shrink. Keep
textual asserts only for true textual contracts (manifest/workflow/parity
markers); convert the rest to behaviour tests importing the module.
"""
import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent

_READ_ASSIGN = re.compile(
    r"(?:const|let|var)\s+([A-Za-z_$][\w$]*)\s*=\s*[^;\n]*"
    r"(?:readFileSync|readFile|\bread\s*\()[^;\n]*"
)
_DERIVED_ASSIGN = re.compile(
    r"(?:const|let|var)\s+([A-Za-z_$][\w$]*)\s*=\s*"
    r"(?:await\s+)?\(?\s*([A-Za-z_$][\w$]*)"
)
_ASSERT_MATCH = re.compile(
    r"assert\.(?:match|doesNotMatch)\(\s*(?:await\s+)?\(?\s*"
    r"([A-Za-z_$][\w$]*)?"
)


def source_text_assert_count(text: str) -> int:
    """Count assert.match/doesNotMatch calls on file-content variables."""
    source_vars = set(_READ_ASSIGN.findall(text))
    # Propagate through derivations: const css = html.match(...), etc.
    for _ in range(4):
        grown = {
            name
            for name, base in _DERIVED_ASSIGN.findall(text)
            if base in source_vars
        }
        if grown <= source_vars:
            break
        source_vars |= grown
    return sum(
        1 for root in _ASSERT_MATCH.findall(text) if root in source_vars
    )


def count(pattern, paths):
    return sum(len(re.findall(pattern, p.read_text(errors="ignore"))) for p in paths)


def dart_files(app):
    return sorted((ROOT / app / "lib").rglob("*.dart"))


def metrics():
    https = 0
    for app in ("admin_app", "user_app"):
        for p in dart_files(app):
            if p.name in ("network_endpoints.dart", "backend_endpoint.dart"):
                continue
            https += p.read_text(errors="ignore").count("https://")
    giant = sum(
        1
        for app in ("admin_app", "user_app")
        for p in dart_files(app)
        if len(p.read_text(errors="ignore").splitlines()) > 800
    )
    unused = 0
    for app in ("admin_app", "user_app"):
        files = dart_files(app)
        texts = {f: f.read_text(errors="ignore") for f in files}
        test_text = "".join(
            f.read_text(errors="ignore")
            for f in sorted((ROOT / app / "test").rglob("*.dart"))
        )
        for f in files:
            if f.name == "main.dart":
                continue
            # Q3-17: only import/export/part references count, not a
            # basename mentioned in a comment or string.
            # Conditional imports put the filename after `if (...)`.
            ref_re = re.compile(
                r"(?:import|export|part)\b[^;]*['\"][^'\"]*" + re.escape(f.name) + r"['\"]"
            )
            refs = sum(
                1 for q, text in texts.items() if q != f and ref_re.search(text)
            ) + bool(ref_re.search(test_text))
            if refs == 0:
                unused += 1
                print(f"UNUSED: {f.relative_to(ROOT)}")
    # Q3-17: giant files across every surface, empty catches of any
    # shape, https literals in the shared package too.
    giant_all = 0
    for ext in ("*.dart", "*.js", "*.mjs", "*.ts", "*.html", "*.kt", "*.py"):
        for path in ROOT.rglob(ext):
            if ".git" in path.parts or "build" in path.parts:
                continue
            if len(path.read_text(errors="ignore").splitlines()) > 800:
                giant_all += 1
    https += sum(
        p.read_text(errors="ignore").count("https://")
        for p in (ROOT / "packages").rglob("*.dart")
        # #39: the shared endpoint table is an endpoints file, same
        # exemption as each app's network_endpoints.dart.
        if p.name != "network_endpoints.dart"
    )
    # C10: dead exports / unexported shared files. Every
    # packages/nca_shared/lib/*.dart (except the barrel) must be
    # exported by nca_shared.dart, and every export must exist.
    shared_lib = ROOT / "packages/nca_shared/lib"
    barrel = (shared_lib / "nca_shared.dart").read_text(errors="ignore")
    dead_exports = 0
    for f in sorted(shared_lib.glob("*.dart")):
        if f.name != "nca_shared.dart" and f"export '{f.name}';" not in barrel:
            dead_exports += 1
            print(f"UNEXPORTED shared file: {f.name}")
    for name in re.findall(r"export '([^']+)'", barrel):
        if not (shared_lib / name).is_file():
            dead_exports += 1
            print(f"DEAD export in nca_shared.dart: {name}")
    return {
        "dead_shared_exports": dead_exports,
        "giant_files_all_surfaces_over_800_lines": giant_all,
        "empty_catch_admin": count(r"catch\s*\([^)]*\)\s*\{\s*\}", dart_files("admin_app")),
        "empty_catch_viewer": count(r"catch\s*\([^)]*\)\s*\{\s*\}", dart_files("user_app")),
        "unused_dart_files": unused,
        "silent_catch_admin": count(r"catch \(_\)", dart_files("admin_app")),
        "silent_catch_viewer": count(r"catch \(_\)", dart_files("user_app")),
        # Remaining-items batch: silent catchError((_)...) was invisible
        # to the catch (_) metric, and packages/ was not counted at all.
        # Both are zero in Dart now (JS-string catches in the detector
        # files are the documented admin remainder above).
        "silent_catch_error": count(
            r"catchError\(\((?:Object )?_\)",
            dart_files("admin_app") + dart_files("user_app")
            + sorted((ROOT / "packages").rglob("*.dart")),
        ),
        # error_logging.dart is the logger itself: its best-effort frame
        # printing catch cannot log through itself (would recurse/throw).
        "silent_catch_shared": count(
            r"catch \(_\)",
            [p for p in sorted((ROOT / "packages").rglob("*.dart"))
             if p.name != "error_logging.dart"],
        ),
        "source_text_asserts": sum(
            source_text_assert_count(p.read_text(errors="ignore"))
            for p in sorted((ROOT / "scripts").glob("test_*.mjs"))
        ),
        "https_literals_outside_endpoints": https,
        # Q-11: scope gaps closed -- web player/shell silent catches,
        # Dart source-text asserts, JS https literals now ratcheted
        # at measured ceilings (2026-12-22); only shrink.
        "silent_catch_web": count(
            r"catch\s*\([^)]*\)\s*\{\s*\}|catch\s*\(\s*_\s*\)",
            [ROOT / "user_app/web/player.js", ROOT / "user_app/web/shell.js"],
        ),
        "dart_source_text_asserts": sum(
            len(__import__("re").findall(r"\bexpect\(", p.read_text(errors="ignore")))
            for app in ("admin_app", "user_app")
            for p in sorted((ROOT / app / "test").rglob("*.dart"))
            if "readAsString" in p.read_text(errors="ignore")
            or "File(" in p.read_text(errors="ignore")
        ),
        "https_literals_js": sum(
            p.read_text(errors="ignore").count("https://")
            for pattern in ("cloudflare/**/*.js", "cloudflare/**/*.mjs",
                            "vercel/**/*.js", "supabase/functions/_shared/*.mjs",
                            "user_app/web/*.js")
            for p in ROOT.glob(pattern)
            if "test" not in p.name
        ),
        "giant_dart_files_over_800_lines": giant,
    }


def main() -> int:
    ceilings = json.loads((ROOT / "scripts/quality_ratchets.json").read_text())
    failed = False
    for name, value in metrics().items():
        ceiling = ceilings[name]
        status = "OK" if value <= ceiling else "FAIL"
        if value > ceiling:
            failed = True
        hint = " (lower the ceiling!)" if value < ceiling else ""
        print(f"{status}: {name} = {value} (ceiling {ceiling}){hint}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
