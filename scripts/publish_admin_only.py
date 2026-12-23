#!/usr/bin/env python3
"""Publish the signed Admin-only APK into a feed checkout (Q3-28).

Extracted from the inline heredoc in build-apks.yml. Run from the
feed worktree root; verifies signing continuity against the published
feed before replacing anything, then writes admin-latest.json.
Env: ANDROID_BUILD_TOOLS, NCA_ADMIN_VERSION. Arg: candidate APK path.
"""
import json
import os
import shutil
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from verify_android_update_signing import check_update  # noqa: E402
from write_android_release_metadata import release_metadata  # noqa: E402


def publish(candidate: Path, output: Path, version: str, tools: Path) -> dict:
    check_update("Admin", feed_dir=output, new_path=candidate,
                 apksigner=str(tools / "apksigner"), aapt=str(tools / "aapt"))
    manifest = release_metadata("Admin", candidate, version,
                                apksigner=str(tools / "apksigner"),
                                aapt=str(tools / "aapt"))
    output.mkdir(parents=True, exist_ok=True)
    shutil.copy2(candidate, output / "NCA-admin-arm64-v8a-latest.apk")
    (output / "admin-latest.json").write_text(
        json.dumps(manifest, separators=(",", ":")), encoding="utf-8")
    return manifest


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("Usage: publish_admin_only.py <candidate.apk>")
    publish(Path(sys.argv[1]), Path("public/releases"),
            os.environ["NCA_ADMIN_VERSION"], Path(os.environ["ANDROID_BUILD_TOOLS"]))
