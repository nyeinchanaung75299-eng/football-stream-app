#!/usr/bin/env python3
"""Print the snapshot filename from a project-backup manifest (Q3-28).

Extracted from inline ``python3 -c`` in project-source-backup.yml so
the parsing is unit-tested instead of living in workflow YAML.
Usage: backup_manifest_filename.py <source-latest.json>
"""
import json
import sys
from pathlib import Path


def manifest_filename(path: Path) -> str:
    data = json.loads(path.read_text(encoding="utf-8"))
    name = data.get("filename")
    if not isinstance(name, str) or not name or "/" in name or "\\" in name:
        raise ValueError("backup manifest has no safe filename")
    return name


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("Usage: backup_manifest_filename.py <source-latest.json>")
    print(manifest_filename(Path(sys.argv[1])))
