#!/usr/bin/env python3
"""Exit 3 when repository-trees metadata is unchanged apart from fetched_at.

Used by sync-repository-trees.yml to skip the feed commit. This lives in a
script instead of an inline heredoc: YAML block indentation left the heredoc
delimiter indented, so bash never saw the terminator and the step died with
a syntax error on every run.
"""
import json
import sys
from pathlib import Path


def strip_fetched_at(document: dict) -> dict:
    return {k: v for k, v in document.items() if k != "fetched_at"}


def main(argv: list[str]) -> int:
    new_path = Path(argv[1]) if len(argv) > 1 else Path("/tmp/repository-trees.json")
    old_path = Path(argv[2]) if len(argv) > 2 else Path("public/repository-trees.json")
    new = json.loads(new_path.read_text(encoding="utf-8"))
    if old_path.is_file():
        old = json.loads(old_path.read_text(encoding="utf-8"))
        if strip_fetched_at(old) == strip_fetched_at(new):
            print("Repository trees unchanged apart from fetched_at; skipping commit.")
            return 3
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
