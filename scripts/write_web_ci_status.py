#!/usr/bin/env python3
"""Web CI status payload (Q-13, extracted from deploy-web.yml heredoc).

Usage: write_web_ci_status.py <output.json>
Reads BUILD_RESULT/BUNDLE_RESULT/DEPLOY_RESULT/HEAD_SHA/RUN_ID/RUN_NUMBER.
"""
import json
import os
import sys
from datetime import UTC, datetime
from pathlib import Path


def status_payload(env: dict) -> dict:
    build, deploy, bundle = env["BUILD_RESULT"], env["DEPLOY_RESULT"], env["BUNDLE_RESULT"]
    return {
        "sha": env["HEAD_SHA"],
        "run_id": int(env["RUN_ID"]),
        "run_number": int(env["RUN_NUMBER"]),
        "workflow": "Build and Deploy Web Viewer",
        "build": build,
        "bundle": bundle,
        "deploy": deploy,
        "overall": "success" if build == deploy == bundle == "success" else "failure",
        "artifact": "NCA-Web",
        "viewer_url": "https://nyeinchanaung75299-eng.github.io/football-stream-app/",
        "admin_url": "https://nyeinchanaung75299-eng.github.io/football-stream-app/admin/",
        "updated_at": datetime.now(UTC).isoformat(),
    }


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("Usage: write_web_ci_status.py <output.json>")
    Path(sys.argv[1]).write_text(
        json.dumps(status_payload(os.environ), separators=(",", ":")),
        encoding="utf-8")
