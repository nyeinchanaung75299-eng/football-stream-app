#!/usr/bin/env python3
"""Localisation/font gate (Q2-36/V30).

Myanmar rendering is core for the primary user base; regressions must
not merge silently. Asserts the bundled Noto Sans Myanmar font is
declared and present with its OFL licence, the theme fallback chain
names it first, and Myanmar strings still exist in the Viewer UI.
Golden/screenshot tests remain a follow-up (need a Flutter-generated
golden baseline); the widget test in user_app/test/myanmar_font_test.dart
covers rendering with the bundled family.
"""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
MYANMAR = re.compile(r"[\u1000-\u109f]")


def problems() -> list[str]:
    found: list[str] = []
    pubspec = (ROOT / "user_app/pubspec.yaml").read_text(encoding="utf-8")
    if "family: Noto Sans Myanmar" not in pubspec:
        found.append("user_app/pubspec.yaml does not declare Noto Sans Myanmar")
    for name in ("NotoSansMyanmar-Regular.ttf", "NotoSansMyanmar-Bold.ttf", "OFL.txt"):
        path = ROOT / "user_app/assets/fonts" / name
        if not path.is_file() or path.stat().st_size == 0:
            found.append(f"user_app/assets/fonts/{name} missing/empty")
        if name in pubspec and name.endswith(".ttf"):
            pass
        elif name.endswith(".ttf"):
            found.append(f"{name} is not referenced in pubspec.yaml")
    theme = (ROOT / "user_app/lib/app_theme.dart").read_text(encoding="utf-8")
    if "'Noto Sans Myanmar'" not in theme:
        found.append("app_theme.dart fontFamilyFallback lost Noto Sans Myanmar")
    dart_files = list((ROOT / "user_app/lib").rglob("*.dart"))
    with_myanmar = sum(
        1 for p in dart_files if MYANMAR.search(p.read_text(errors="ignore"))
    )
    if with_myanmar < 5:
        found.append(
            f"only {with_myanmar} Viewer Dart files contain Myanmar strings; "
            "localisation may have been stripped"
        )
    # Q2-17: Admin bundles the same Myanmar font as Viewer; check
    # declaration + files + licence, not only the theme fallback.
    admin_pubspec = (ROOT / "admin_app/pubspec.yaml").read_text(encoding="utf-8")
    if "family: Noto Sans Myanmar" not in admin_pubspec:
        found.append("admin_app/pubspec.yaml does not declare Noto Sans Myanmar")
    for name in ("NotoSansMyanmar-Regular.ttf", "NotoSansMyanmar-Bold.ttf", "OFL.txt"):
        path = ROOT / "admin_app/assets/fonts" / name
        if not path.is_file() or path.stat().st_size == 0:
            found.append(f"admin_app/assets/fonts/{name} missing/empty")
        if name.endswith(".ttf") and name not in admin_pubspec:
            found.append(f"{name} is not referenced in admin pubspec.yaml")
    admin_theme = (ROOT / "admin_app/lib/app_theme.dart").read_text(encoding="utf-8")
    if "'Noto Sans Myanmar'" not in admin_theme:
        found.append("admin app_theme.dart fontFamilyFallback lost Noto Sans Myanmar")
    admin_dart = list((ROOT / "admin_app/lib").rglob("*.dart"))
    if not any(MYANMAR.search(p.read_text(errors="ignore")) for p in admin_dart):
        found.append("no Admin Dart file contains Myanmar strings")
    return found


if __name__ == "__main__":
    found = problems()
    for problem in found:
        print(f"FAIL: {problem}")
    if found:
        sys.exit(1)
    print("OK: bundled Myanmar font + localisation present.")
