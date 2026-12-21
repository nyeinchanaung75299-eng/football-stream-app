#!/usr/bin/env python3
"""Branch-protection payload + --check behaviour (Q3-3)."""
import importlib.util
import io
import json
import os
import unittest
import urllib.error
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location(
    "apply_branch_protection", ROOT / "scripts/apply_branch_protection.py")
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)


class BranchProtectionTest(unittest.TestCase):
    def test_payload_requires_all_always_on_gates(self):
        body = mod.payload()
        contexts = body["required_status_checks"]["contexts"]
        self.assertEqual(
            contexts,
            ["All checks", "Repo guards, syntax and hygiene",
             "Security scanners"],
        )
        self.assertFalse(body["allow_force_pushes"])
        self.assertFalse(body["allow_deletions"])
        self.assertIsNone(body["required_pull_request_reviews"])

    def test_contexts_are_real_job_names(self):
        job_names = set()
        for workflow in (ROOT / ".github/workflows").glob("*.yml"):
            for line in workflow.read_text(encoding="utf-8").splitlines():
                if line.startswith("    name: "):
                    job_names.add(line[len("    name: "):].strip())
        for context in mod.REQUIRED_CONTEXTS:
            self.assertIn(context, job_names)

    def test_check_reports_403_without_crashing(self):
        error = urllib.error.HTTPError(
            "https://api.github.com/x", 403, "Forbidden", {}, io.BytesIO(b"{}"))
        with mock.patch.dict(os.environ, {"GH_TOKEN": "fixture"}), \
                mock.patch.object(mod.urllib.request, "urlopen",
                                  side_effect=error), \
                mock.patch("sys.argv", ["apply_branch_protection.py", "--check"]):
            self.assertEqual(mod.main(), 1)

    def test_check_passes_when_contexts_enforced(self):
        current = {"required_status_checks": {"contexts": mod.REQUIRED_CONTEXTS}}
        response = io.BytesIO(json.dumps(current).encode())
        response.__enter__ = lambda self: self
        response.__exit__ = lambda self, *args: False
        with mock.patch.dict(os.environ, {"GH_TOKEN": "fixture"}), \
                mock.patch.object(mod.urllib.request, "urlopen",
                                  return_value=response), \
                mock.patch("sys.argv", ["apply_branch_protection.py", "--check"]):
            self.assertEqual(mod.main(), 0)


if __name__ == "__main__":
    unittest.main()
