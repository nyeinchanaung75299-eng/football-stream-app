#!/usr/bin/env python3
"""Next-audit Quality/CI batch tests (Q/Q2)."""
import pathlib
import sys
import tarfile
import tempfile
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import check_no_live_network_tests
import check_ratchet_base
import check_test_wiring
import version_code
import web_bundle_metadata
import write_web_ci_status

ROOT = pathlib.Path(__file__).resolve().parent.parent


class WiringTest(unittest.TestCase):
    def test_echo_does_not_wire(self):
        lines = check_test_wiring.blocking_run_lines(
            "jobs:\n  a:\n    steps:\n      - run: echo test_foo.mjs\n")
        self.assertFalse(check_test_wiring.wired_in(lines, "scripts/test_foo.mjs", "test_foo.mjs"))

    def test_continue_on_error_does_not_wire(self):
        lines = check_test_wiring.blocking_run_lines(
            "      - name: x\n        continue-on-error: true\n        run: node --test scripts/test_foo.mjs\n")
        self.assertEqual(lines, [])

    def test_node_test_wires(self):
        lines = check_test_wiring.blocking_run_lines(
            "      - run: node --test scripts/test_foo.mjs\n")
        self.assertTrue(check_test_wiring.wired_in(lines, "scripts/test_foo.mjs", "test_foo.mjs"))


class RatchetBaseTest(unittest.TestCase):
    def test_current_tree_not_raised_vs_head(self):
        self.assertEqual(check_ratchet_base.problems("HEAD"), [])


class VersionCodeTest(unittest.TestCase):
    def test_last_published_floor(self):
        self.assertEqual(version_code.build_number(1, 99999), 100000)
        self.assertEqual(version_code.build_number(100, 10), 42100)


class ExtractedScriptsTest(unittest.TestCase):
    def test_web_ci_status(self):
        payload = write_web_ci_status.status_payload({
            "BUILD_RESULT": "success", "DEPLOY_RESULT": "success",
            "BUNDLE_RESULT": "failure", "HEAD_SHA": "abc",
            "RUN_ID": "1", "RUN_NUMBER": "2"})
        self.assertEqual(payload["overall"], "failure")

    def test_bundle_metadata(self):
        with tempfile.TemporaryDirectory() as tmp:
            archive = pathlib.Path(tmp) / "b.tar.gz"
            member = pathlib.Path(tmp) / "a.txt"
            member.write_text("x")
            with tarfile.open(archive, "w:gz") as tar:
                tar.add(member, arcname="a.txt")
            data = web_bundle_metadata.metadata(archive, "sha123")
            self.assertEqual(data["files"], 1)
            self.assertEqual(len(data["sha256"]), 64)


class NoLiveNetworkTest(unittest.TestCase):
    def test_global_this_fetch_flagged(self):
        self.assertEqual(
            check_no_live_network_tests.problems_in("await globalThis.fetch(url)"), [1])
        self.assertEqual(
            check_no_live_network_tests.problems_in("globalThis.fetch = stub"), [])


if __name__ == "__main__":
    unittest.main()
