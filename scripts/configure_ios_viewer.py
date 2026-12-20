#!/usr/bin/env python3
"""Patch the generated Viewer iOS tree (Q2-11).

Replaces the inline plist heredoc in build-apks.yml. Adds ATS cleartext
exceptions for the same stream-origin hosts the Android network config
allows (scripts/platform_versions.py is the single source).

Usage: configure_ios_viewer.py <app_dir>
"""
import plistlib
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from platform_versions import CLEARTEXT_HOSTS  # noqa: E402


def configure(app_dir: Path) -> None:
    plist_path = app_dir / "ios/Runner/Info.plist"
    if not plist_path.is_file():
        raise SystemExit(f"Missing {plist_path}; run flutter create --platforms=ios first.")
    with plist_path.open("rb") as handle:
        data = plistlib.load(handle)
    ats = data.setdefault("NSAppTransportSecurity", {})
    domains = ats.setdefault("NSExceptionDomains", {})
    for host in CLEARTEXT_HOSTS:
        domains[host] = {
            "NSExceptionAllowsInsecureHTTPLoads": True,
            "NSIncludesSubdomains": False,
        }
    with plist_path.open("wb") as handle:
        plistlib.dump(data, handle)


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("Usage: configure_ios_viewer.py <app_dir>")
    configure(Path(sys.argv[1]))
