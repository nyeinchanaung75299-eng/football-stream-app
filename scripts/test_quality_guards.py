#!/usr/bin/env python3
"""Tests for Quality-11/12 ratchet and coverage guard scripts.

Q2-08/Q2-17/Q2-19/Q2-22/Q2-31/Q2-34 guard coverage lives here too, so
`make test-python` (unittest discover, same as CI) exercises every guard.
"""
import importlib.util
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


def load_module(name):
    spec = importlib.util.spec_from_file_location(
        name, ROOT / "scripts" / f"{name}.py"
    )
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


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

    def test_coverage_floor_fails_closed(self):
        """Q2-08: missing/empty/malformed lcov must fail, never skip."""
        with tempfile.TemporaryDirectory() as tmp:
            missing = pathlib.Path(tmp) / "nope.info"
            result = run("scripts/check_coverage_floor.py", str(missing), "44")
            self.assertEqual(result.returncode, 1, result.stdout)
            self.assertIn("Failing closed", result.stdout)

            empty = pathlib.Path(tmp) / "empty.info"
            empty.write_text("")
            result = run("scripts/check_coverage_floor.py", str(empty), "44")
            self.assertEqual(result.returncode, 1, result.stdout)

            malformed = pathlib.Path(tmp) / "bad.info"
            malformed.write_text("SF:lib/a.dart\nLF:many\nLH:5\n")
            result = run("scripts/check_coverage_floor.py", str(malformed), "44")
            self.assertEqual(result.returncode, 1, result.stdout)
            self.assertIn("malformed", result.stdout)

    def test_coverage_floor_app_mode_reads_floors_json(self):
        with tempfile.TemporaryDirectory() as tmp:
            lcov = pathlib.Path(tmp) / "lcov.info"
            # 50% clears the committed 44% admin floor; 40% does not.
            lcov.write_text("SF:lib/a.dart\nLF:10\nLH:5\nend_of_record\n")
            ok = run(
                "scripts/check_coverage_floor.py", "--app", "admin_app", str(lcov)
            )
            self.assertEqual(ok.returncode, 0, ok.stdout)
            self.assertIn("floor 46.00%", ok.stdout)
            lcov.write_text("SF:lib/a.dart\nLF:10\nLH:4\nend_of_record\n")
            bad = run(
                "scripts/check_coverage_floor.py", "--app", "user_app", str(lcov)
            )
            self.assertEqual(bad.returncode, 1, bad.stdout)
            unknown = run(
                "scripts/check_coverage_floor.py", "--app", "nope", str(lcov)
            )
            self.assertEqual(unknown.returncode, 1, unknown.stdout)

    def test_source_text_assert_classifier(self):
        """Q2-19: behaviour asserts are not source-text asserts."""
        ratchets = load_module("check_quality_ratchets")
        count = ratchets.source_text_assert_count
        source = (
            "const native = readFileSync('a.kt', 'utf8');\n"
            "const css = native.match(/x/)[0];\n"
            "assert.match(native, /foo/);\n"
            "assert.doesNotMatch(css, /bar/);\n"
            "assert.match(response.headers.get('x'), /ok/);\n"
            "assert.match(caption, /SHA-256/);\n"
        )
        self.assertEqual(count(source), 2)
        self.assertEqual(count("assert.match(body, /x/);\n"), 0)

    def test_docs_guard(self):
        result = run("scripts/check_docs.py")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_docs_guard_detects_duplicate_and_broken_link(self):
        docs = load_module("check_docs")
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            (root / "docs" / "archive").mkdir(parents=True)
            (root / "docs" / "README.md").write_text("# Index\n")
            (root / "docs" / "OLD.md").write_text("old\n")
            (root / "docs" / "archive" / "OLD.md").write_text("old\n")
            (root / "GUIDE.md").write_text("[missing](nope.md)\n")
            problems = docs.problems(root)
            self.assertTrue(any("duplicates" in p for p in problems), problems)
            self.assertTrue(any("broken relative link" in p for p in problems), problems)
            self.assertTrue(any("not linked" in p for p in problems), problems)

    def test_fakes_parity_guard(self):
        result = run("scripts/check_test_support_parity.py")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_no_live_network_guard(self):
        result = run("scripts/check_no_live_network_tests.py")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        guard = load_module("check_no_live_network_tests")
        self.assertEqual(guard.problems_in("await fetch('https://x.test');"), [1])
        self.assertEqual(guard.problems_in("await worker.fetch(req, env);"), [])
        self.assertEqual(
            guard.problems_in("globalThis.fetch = async () => Response.json({});"),
            [],
        )

    def test_toolchain_check(self):
        result = run("scripts/check_toolchain.py", "node", "python")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        unknown = run("scripts/check_toolchain.py", "cobol")
        self.assertEqual(unknown.returncode, 2, unknown.stdout)
        toolchain = load_module("check_toolchain")
        self.assertEqual(toolchain.parse_version("v24.22.3"), (24, 22, 3))
        self.assertIsNone(toolchain.parse_version("no version here"))


if __name__ == "__main__":
    unittest.main()
