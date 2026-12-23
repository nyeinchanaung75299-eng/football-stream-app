#!/usr/bin/env python3
"""Q-13: publish the signed Viewer APK into the feed worktree.

Extracted verbatim from the publish-viewer-apk.yml heredoc so the logic
is unit-testable. Env: FEED_DIR, APK, TOOLS_DIR, VIEWER_VERSION,
RELEASE_NOTES. PYTHONPATH must include scripts/ (the workflow sets it).
"""
import json
import os
from pathlib import Path
import shutil

from verify_android_permissions import verify
from verify_android_update_signing import check_update, digest_file, published_apk
from write_android_release_metadata import release_metadata


def publish(env=None):
    env = os.environ if env is None else env
    feed = Path(env["FEED_DIR"]) / "public/releases"
    apk = Path(env["APK"])
    previous = published_apk(feed, "Viewer")
    if digest_file(previous) == digest_file(apk):
        print("This signed Viewer build is already published.")
        return False
    tools = Path(env["TOOLS_DIR"])
    aapt = str(tools / "aapt")
    apksigner = str(tools / "apksigner")
    verify(apk, aapt)
    check_update("Viewer", feed_dir=feed, new_path=apk, apksigner=apksigner, aapt=aapt)
    manifest = release_metadata("Viewer", apk, env["VIEWER_VERSION"],
                                apksigner=apksigner, aapt=aapt)
    manifest["notes"] = env["RELEASE_NOTES"]
    shutil.copy2(apk, previous)
    (feed / "latest.json").write_text(
        json.dumps(manifest, separators=(",", ":")) + "\n", encoding="utf-8")
    print(f"Published Viewer manifest for build {manifest['build_number']}.")
    return True


if __name__ == "__main__":
    publish()
