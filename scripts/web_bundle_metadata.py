#!/usr/bin/env python3
"""Web bundle metadata (Q-13, extracted from deploy-web.yml heredoc).

Usage: web_bundle_metadata.py <archive.tar.gz> <output.json>
Records source commit (GITHUB_SHA), sha256, size, file count.
"""
import hashlib
import json
import os
import sys
import tarfile
from datetime import UTC, datetime
from pathlib import Path


def metadata(archive: Path, source_commit: str) -> dict:
    with tarfile.open(archive) as bundle:
        files = sum(item.isfile() for item in bundle)
    return {
        "source_commit": source_commit,
        "sha256": hashlib.sha256(archive.read_bytes()).hexdigest(),
        "size_bytes": archive.stat().st_size,
        "files": files,
        "built_at": datetime.now(UTC).isoformat(),
    }


if __name__ == "__main__":
    if len(sys.argv) != 3:
        raise SystemExit("Usage: web_bundle_metadata.py <archive> <output.json>")
    data = metadata(Path(sys.argv[1]), os.environ.get("GITHUB_SHA", ""))
    Path(sys.argv[2]).write_text(json.dumps(data) + "\n", encoding="utf-8")
    print(f"bundle metadata: {data['files']} files, {data['size_bytes']} bytes")
