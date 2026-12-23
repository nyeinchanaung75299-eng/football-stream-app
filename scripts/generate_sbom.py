#!/usr/bin/env python3
"""Minimal CycloneDX SBOM from pubspec.lock files (Q2-15).

Published APKs/web bundle get build-provenance attestation in CI; this
records the resolved Dart dependency set that went into them. Uploaded
as a release artifact, never shipped to users.

Usage: generate_sbom.py <output.json> [app_dir...]
"""
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def locked_packages(app_dir: Path) -> list[dict]:
    lock = app_dir / "pubspec.lock"
    if not lock.is_file():
        return []
    components = []
    current = None
    for line in lock.read_text(encoding="utf-8").splitlines():
        match = re.match(r"^  ([A-Za-z0-9_]+):$", line)
        if match:
            current = {"type": "library", "name": match.group(1)}
            components.append(current)
            continue
        version = re.match(r'^    version: "([^"]+)"$', line)
        if version and current is not None:
            current["version"] = version.group(1)
            current["purl"] = f"pkg:pub/{current['name']}@{version.group(1)}"
        # Q2-14: record lockfile hash + dependency scope + source so
        # the SBOM can verify what was resolved, not just name it.
        sha = re.match(r'^      sha256: "([0-9a-f]{64})"$', line)
        if sha and current is not None:
            current["hashes"] = [{"alg": "SHA-256", "content": sha.group(1)}]
        dep = re.match(r'^    dependency: "?([^"]+)"?$', line)
        if dep and current is not None:
            current.setdefault("properties", []).append(
                {"name": "nca:dependency-scope", "value": dep.group(1)})
        url = re.match(r'^      url: "([^"]+)"$', line)
        if url and current is not None:
            current["externalReferences"] = [
                {"type": "distribution", "url": url.group(1)}]
    return [c for c in components if "version" in c]


if __name__ == "__main__":
    if len(sys.argv) < 2:
        raise SystemExit("Usage: generate_sbom.py <output.json> [app_dir...]")
    apps = [Path(arg) for arg in sys.argv[2:]] or [ROOT / "user_app", ROOT / "admin_app"]
    components: dict[str, dict] = {}
    for app in apps:
        for component in locked_packages(app):
            components[component["purl"]] = component
    # Q2-14: native/plugin components are the direct pub deps that
    # ship platform code; licence text is not in pubspec.lock, so it
    # is recorded as unknown rather than invented.
    for component in components.values():
        component.setdefault("properties", []).append(
            {"name": "nca:license", "value": "unknown-not-in-lockfile"})
    sbom = {
        "bomFormat": "CycloneDX",
        "specVersion": "1.5",
        "version": 1,
        "metadata": {"tools": [{"vendor": "nca", "name": "generate_sbom.py"}]},
        "components": sorted(components.values(), key=lambda c: c["name"]),
    }
    Path(sys.argv[1]).write_text(json.dumps(sbom, indent=2) + "\n", encoding="utf-8")
    print(f"SBOM: {len(components)} components -> {sys.argv[1]}")
