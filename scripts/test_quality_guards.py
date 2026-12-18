#!/usr/bin/env python3
"""Tests for Quality-11/12 ratchet and coverage guard scripts."""
import pathlib
import subprocess
import sys
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent


def run(*args):
    return subprocess.run(
        [sys.executable, *args], capture_output=True, text=True, cwd=ROOT
    )


class QualityGuardsTest(unittest.TestCase):
    def test_every_node_test_is_wired(self):
        result = run("scripts/check_test_wiring.py")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_ratchets_hold(self):
        result = run("scripts/check_quality_ratchets.py")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_coverage_floor_pass_and_fail(self):
        with tempfile.TemporaryDirectory() as tmp:
            lcov = pathlib.Path(tmp) / "lcov.info"
            lcov.write_text("SF:lib/a.dart\nLF:10\nLH:5\nend_of_record\n")
            ok = run("scripts/check_coverage_floor.py", str(lcov), "50", "demo")
            self.assertEqual(ok.returncode, 0, ok.stdout)
            bad = run("scripts/check_coverage_floor.py", str(lcov), "51", "demo")
            self.assertEqual(bad.returncode, 1, bad.stdout)


if __name__ == "__main__":
    unittest.main()
