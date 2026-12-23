#!/usr/bin/env python3
"""Tests for Q3 quality guards added 2026-12-21 (batch E)."""
import json
import os
import pathlib
import subprocess
import tempfile
import unittest

import check_coverage_floor
import check_deployed_drift
import check_docs
import check_duplicate_lib_ratchet
import check_pubspec_parity
import check_ruff_ratchet

ROOT = pathlib.Path(__file__).resolve().parent.parent


class PubspecParityTests(unittest.TestCase):
    def test_parse(self):
        env, deps = check_pubspec_parity.parse_pubspec(
            'environment:\n  sdk: ">=3.13.0 <4.0.0"\n  flutter: ">=3.50.3"\n'
            "dependencies:\n  flutter:\n    sdk: flutter\n"
            "  http: ^1.2.2 # comment\n  nca_shared:\n    path: ../x\n"
        )
        self.assertEqual(env["sdk"], ">=3.13.0 <4.0.0")
        self.assertEqual(deps, {"http": "^1.2.2"})

    def test_repo_pubspecs_agree(self):
        self.assertEqual(check_pubspec_parity.problems(), [])


class DuplicateLibRatchetTests(unittest.TestCase):
    def test_repo_at_ceiling(self):
        ceiling = json.loads(
            (ROOT / "scripts/duplicate_lib_baseline.json").read_text()
        )["diverged_duplicate_lib_files"]
        self.assertEqual(
            len(check_duplicate_lib_ratchet.diverged_duplicates()), ceiling
        )


class DeadBranchTests(unittest.TestCase):
    def test_no_vpn_fallback_dead_branch_stays_removed(self):
        # V3-47: ENABLE_NO_VPN_FALLBACK was a compile-time dead branch in
        # home_page/source_browser_page; routing is runtime-gated now.
        for app in ("user_app", "admin_app"):
            for f in (ROOT / app / "lib").rglob("*.dart"):
                self.assertNotIn(
                    "ENABLE_NO_VPN_FALLBACK",
                    f.read_text(errors="ignore"),
                    str(f),
                )


class RuffRatchetTests(unittest.TestCase):
    def test_count(self):
        self.assertEqual(check_ruff_ratchet.count_findings("[]"), 0)
        self.assertEqual(check_ruff_ratchet.count_findings('[{"a":1}]'), 1)
        self.assertEqual(check_ruff_ratchet.count_findings(""), 0)


class DeployedDriftTests(unittest.TestCase):
    def test_find_sha_nested(self):
        self.assertEqual(
            check_deployed_drift.find_sha({"data": {"commit": "abcdef123456"}}),
            "abcdef123456",
        )
        self.assertIsNone(check_deployed_drift.find_sha({"status": "ok"}))

    def test_verdicts(self):
        ok, _ = check_deployed_drift.verdict({"sha": "abcdef1"}, "abcdef1234", True)
        self.assertTrue(ok)
        ok, _ = check_deployed_drift.verdict({"sha": "1234567"}, "abcdef1234", True)
        self.assertFalse(ok)
        ok, _ = check_deployed_drift.verdict({}, "abcdef1234", False)
        self.assertTrue(ok)
        ok, _ = check_deployed_drift.verdict({}, "abcdef1234", True)
        self.assertFalse(ok)


class DocsAnchorTests(unittest.TestCase):
    def test_slug(self):
        self.assertEqual(check_docs.slug("Quality gates (Q3-4)"), "quality-gates-q3-4")

    def test_broken_anchor_detected(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            (root / "docs").mkdir()
            (root / "docs" / "archive").mkdir()
            (root / "docs" / "README.md").write_text("[a](a.md)\n")
            (root / "docs" / "a.md").write_text("# Title\n[bad](#missing)\n")
            found = check_docs.problems(root)
            self.assertTrue(any("broken anchor" in item for item in found))


class CoveragePerFileScopeTests(unittest.TestCase):
    def test_per_file_scoped_per_app(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            floors = tmp_path / "floors.json"
            floors.write_text(
                json.dumps(
                    {
                        "admin_app": 10.0,
                        "user_app": 10.0,
                        "per_file": {"admin_app": {"lib/x.dart": 90.0}},
                    }
                )
            )
            lcov = tmp_path / "lcov.info"
            lcov.write_text("SF:lib/x.dart\nLF:10\nLH:5\nend_of_record\n")
            original = check_coverage_floor.FLOORS
            check_coverage_floor.FLOORS = floors
            try:
                # Viewer run must not be failed by the Admin per-file floor.
                self.assertEqual(
                    check_coverage_floor.main(["prog", "--app", "user_app", str(lcov)]), 0
                )
                self.assertEqual(
                    check_coverage_floor.main(["prog", "--app", "admin_app", str(lcov)]), 1
                )
            finally:
                check_coverage_floor.FLOORS = original


STUB_FLUTTER = """#!/usr/bin/env bash
# Stub flutter: writes coverage/lcov.info; segfaults once for a marker
# file when it appears in a multi-file invocation (Q3-15 split test).
mkdir -p coverage
printf 'SF:lib/x.dart\\nLF:1\\nLH:1\\nend_of_record\\n' > coverage/lcov.info
if [ -n "$SEGFAULT_FILE" ]; then
  count=0
  for arg in "$@"; do
    case "$arg" in test/*_test.dart) count=$((count+1));; esac
  done
  for arg in "$@"; do
    if [ "$arg" = "$SEGFAULT_FILE" ] && [ "$count" -gt 1 ]; then
      echo 'Shell subprocess crashed with segmentation fault.'
      exit 1
    fi
  done
fi
if [ -n "$FAIL_HARD" ]; then echo 'real test failure'; exit 1; fi
echo ok
"""


class AdminCoverageChunkTests(unittest.TestCase):
    def run_chunks(self, env_extra):
        tmp = tempfile.mkdtemp()
        app = pathlib.Path(tmp) / "admin_app"
        (app / "test").mkdir(parents=True)
        for index in range(8):
            (app / "test" / f"t{index}_test.dart").write_text("// test\n")
        stub = pathlib.Path(tmp) / "flutter"
        stub.write_text(STUB_FLUTTER)
        stub.chmod(0o755)
        env = {
            **os.environ,
            "FLUTTER_BIN": str(stub),
            "ADMIN_LCOV_DIR": str(pathlib.Path(tmp) / "lcov"),
            "CHUNK_TIMEOUT": "30s",
            **env_extra,
        }
        result = subprocess.run(
            ["bash", str(ROOT / "scripts/run_admin_coverage_chunks.sh"), str(app)],
            capture_output=True,
            text=True,
            env=env,
            timeout=120,
        )
        return result, app

    def test_all_chunks_pass(self):
        result, app = self.run_chunks({})
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue((app / "coverage/lcov.info").is_file())

    def test_segfault_chunk_splits_and_recovers(self):
        result, app = self.run_chunks({"SEGFAULT_FILE": "test/t1_test.dart"})
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("crashed in chunk", result.stdout)

    def test_real_failure_fails_closed(self):
        result, _ = self.run_chunks({"FAIL_HARD": "1"})
        self.assertNotEqual(result.returncode, 0)


if __name__ == "__main__":
    unittest.main()
