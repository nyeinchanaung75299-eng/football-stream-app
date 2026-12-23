#!/usr/bin/env python3
"""Merge chunked lcov files by file/line, max hit count (Q3-15).

Extracted from verify-apps.yml inline heredoc so the
coverage merge logic is unit-tested. Plain concatenation multiplies LF
and understates coverage.
Usage: merge_lcov.py <in.info>... <out.info>
"""
import glob
import pathlib
import sys


def merge(paths):
    hits = {}
    for name in paths:
        source = None
        for line in pathlib.Path(name).read_text(errors="ignore").splitlines():
            if line.startswith("SF:"):
                source = line[3:]
                hits.setdefault(source, {})
            elif line.startswith("DA:") and source:
                num, _, count = line[3:].partition(",")
                hits[source][int(num)] = max(
                    hits[source].get(int(num), 0), int(count.split(",")[0])
                )
    out = []
    for source in sorted(hits):
        lines = hits[source]
        out.append(f"SF:{source}")
        out += [f"DA:{n},{lines[n]}" for n in sorted(lines)]
        out.append(f"LF:{len(lines)}")
        out.append(f"LH:{sum(1 for v in lines.values() if v > 0)}")
        out.append("end_of_record")
    return "\n".join(out) + "\n"


if __name__ == "__main__":
    *inputs, output = sys.argv[1:]
    expanded = sorted(p for pattern in inputs for p in glob.glob(pattern))
    if not expanded:
        sys.exit("merge_lcov: no input lcov files")
    pathlib.Path(output).parent.mkdir(parents=True, exist_ok=True)
    pathlib.Path(output).write_text(merge(expanded))
