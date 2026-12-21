#!/usr/bin/env python3
"""Write the mobile CI status JSON for the feed branch (Q3-28).

Extracted from the inline heredoc in build-apks.yml's report job.
Usage: write_mobile_ci_status.py <output.json>  (values from env:
VERIFY_IOS_RESULT, ANDROID_RESULT, HEAD_SHA, RUN_ID, RUN_NUMBER,
ADMIN_ONLY_RELEASE)
"""
import json
import os
import sys
from datetime import datetime, timezone
from pathlib import Path


def status_payload(env: dict) -> dict:
    ios = env["VERIFY_IOS_RESULT"]
    android = env["ANDROID_RESULT"]
    admin_only = env.get("ADMIN_ONLY_RELEASE") == "true"
    return {
        "sha": env["HEAD_SHA"],
        "run_id": int(env["RUN_ID"]),
        "run_number": int(env["RUN_NUMBER"]),
        "workflow": "Build Android APKs",
        "verify_ios": ios,
        "android": android,
        "overall": "success" if android == "success" and (admin_only or ios == "success") else "failure",
        "artifacts": ["NCA-Admin-Release-APKs"] if admin_only else [
            "NCA-Admin-Release-APKs",
            "NCA-Viewer-Release-APKs",
        ],
        "updated_at": datetime.now(timezone.utc).isoformat(),
    }


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("Usage: write_mobile_ci_status.py <output.json>")
    Path(sys.argv[1]).write_text(
        json.dumps(status_payload(dict(os.environ)), separators=(",", ":")),
        encoding="utf-8",
    )
