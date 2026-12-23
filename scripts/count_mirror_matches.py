#!/usr/bin/env python3
"""Print mirror match count (Q-13, extracted from sync-public-feed.yml)."""
import json
import sys
from pathlib import Path

if __name__ == "__main__":
    data = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
    print(f"mirror matches: {len(data)}")
