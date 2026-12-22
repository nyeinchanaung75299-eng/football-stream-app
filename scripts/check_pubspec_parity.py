#!/usr/bin/env python3
"""Pubspec parity guard (Q3-19).

docs/QUALITY_GATES.md: direct dependencies shared by both apps declare
the same constraint in both pubspecs, and every pubspec (both apps +
packages/nca_shared) agrees on the Dart/Flutter SDK constraints --
the Viewer once declared Flutter >=3.44 while nca_shared required
>=3.50, so `pub get` could not resolve on the declared floor.
"""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
PUBSPECS = {
    "admin_app": ROOT / "admin_app/pubspec.yaml",
    "user_app": ROOT / "user_app/pubspec.yaml",
    "nca_shared": ROOT / "packages/nca_shared/pubspec.yaml",
}
APPS = ("admin_app", "user_app")


def parse_pubspec(text: str) -> tuple[dict[str, str], dict[str, str]]:
    """Return (environment constraints, dependency constraints)."""
    env: dict[str, str] = {}
    deps: dict[str, str] = {}
    section = None
    for line in text.splitlines():
        if re.match(r"^(environment|dependencies|dev_dependencies):\s*$", line):
            section = line.split(":")[0]
            continue
        if re.match(r"^[A-Za-z_]+:", line):
            section = None
            continue
        match = re.match(r"^  ([A-Za-z0-9_]+):\s*(.+?)\s*(?:#.*)?$", line)
        if not match or section is None:
            continue
        name, value = match.group(1), match.group(2).strip().strip('"').strip("'")
        if section == "environment":
            env[name] = value
        elif value and not value.startswith(("sdk:", "path:")):
            deps[name] = value
    return env, deps


def problems(root: pathlib.Path = ROOT) -> list[str]:
    found = []
    parsed = {}
    for name, path in PUBSPECS.items():
        rel = path.relative_to(ROOT)
        parsed[name] = parse_pubspec((root / rel).read_text(encoding="utf-8"))
    for key in ("sdk", "flutter"):
        values = {name: env.get(key) for name, (env, _) in parsed.items()}
        if len(set(values.values())) > 1:
            found.append(f"environment.{key} differs across pubspecs: {values}")
    admin_deps, viewer_deps = parsed["admin_app"][1], parsed["user_app"][1]
    for name in sorted(set(admin_deps) & set(viewer_deps)):
        if admin_deps[name] != viewer_deps[name]:
            found.append(
                f"shared dependency {name}: admin {admin_deps[name]!r} "
                f"!= viewer {viewer_deps[name]!r} (Q3-19)"
            )
    # Q-18: unused direct dependency guard. Native/plugin packages
    # that register without a Dart import are allowlisted explicitly.
    native_only = {"media_kit_libs_ios_video", "flutter", "flutter_lints", "flutter_test"}  # analysis_options/sdk
    for name, app_dir in (("admin_app", "admin_app"), ("user_app", "user_app")):
        sources = ""
        for sub in ("lib", "test"):
            for dart in sorted((root / app_dir / sub).rglob("*.dart")):
                sources += dart.read_text(errors="ignore")
        for dep in parsed[name][1]:
            if dep in native_only:
                continue
            if f"package:{dep}/" not in sources:
                found.append(
                    f"{app_dir}: direct dependency {dep} is never imported (Q-18)"
                )
    return found


def main() -> int:
    found = problems()
    if found:
        print("Pubspec parity failures (Q3-19):")
        for problem in found:
            print(f"  {problem}")
        return 1
    print("OK: pubspec SDK + shared dependency constraints agree.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
