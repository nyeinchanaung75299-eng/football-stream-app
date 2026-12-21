"""Operator-script tests (Q3-23) for the quality/removals batch."""
import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import apply_branch_protection
import backup_manifest_filename
import check_coverage_floor
import version_code
import write_mobile_ci_status


class VersionCodeTest(unittest.TestCase):
    def test_formula_and_floor(self):
        self.assertEqual(version_code.build_number(868), 42868)
        self.assertGreater(version_code.build_number(1), version_code.HISTORIC_MAX)
        with self.assertRaises(ValueError):
            version_code.build_number(0)


class BranchProtectionTest(unittest.TestCase):
    def test_payload_requires_aggregator_and_guards_only(self):
        body = apply_branch_protection.payload()
        contexts = body["required_status_checks"]["contexts"]
        self.assertEqual(contexts, ["All checks", "Repo guards, syntax and hygiene", "Security scanners"])
        self.assertFalse(body["allow_force_pushes"])
        self.assertFalse(body["allow_deletions"])
        # Solo owner: no self-approval trap, emergency admin path kept.
        self.assertIsNone(body["required_pull_request_reviews"])
        self.assertFalse(body["enforce_admins"])

    def test_feed_ruleset_blocks_only_destructive_ops(self):
        body = apply_branch_protection.feed_ruleset_payload()
        self.assertEqual(
            body["conditions"]["ref_name"]["include"], ["refs/heads/feed"]
        )
        self.assertEqual(
            {rule["type"] for rule in body["rules"]},
            {"deletion", "non_fast_forward"},
        )

    def test_required_contexts_match_workflow_job_names(self):
        self.assertEqual(apply_branch_protection.missing_contexts(), [])


class BackupManifestTest(unittest.TestCase):
    def test_reads_filename_and_rejects_paths(self):
        with tempfile.TemporaryDirectory() as tmp:
            good = Path(tmp) / "source-latest.json"
            good.write_text(json.dumps({"filename": "NCA-source-abc.zip"}))
            self.assertEqual(
                backup_manifest_filename.manifest_filename(good),
                "NCA-source-abc.zip",
            )
            bad = Path(tmp) / "bad.json"
            bad.write_text(json.dumps({"filename": "../escape.zip"}))
            with self.assertRaises(ValueError):
                backup_manifest_filename.manifest_filename(bad)


class MobileCiStatusTest(unittest.TestCase):
    def _env(self, **over):
        env = {
            "VERIFY_IOS_RESULT": "success",
            "ANDROID_RESULT": "success",
            "HEAD_SHA": "abc123",
            "RUN_ID": "7",
            "RUN_NUMBER": "868",
            "ADMIN_ONLY_RELEASE": "false",
        }
        env.update(over)
        return env

    def test_overall_success_and_admin_only(self):
        self.assertEqual(
            write_mobile_ci_status.status_payload(self._env())["overall"],
            "success",
        )
        admin_only = write_mobile_ci_status.status_payload(
            self._env(VERIFY_IOS_RESULT="skipped", ADMIN_ONLY_RELEASE="true")
        )
        self.assertEqual(admin_only["overall"], "success")
        self.assertEqual(admin_only["artifacts"], ["NCA-Admin-Release-APKs"])
        failed = write_mobile_ci_status.status_payload(
            self._env(ANDROID_RESULT="failure")
        )
        self.assertEqual(failed["overall"], "failure")


class CoverageFloorGuardTest(unittest.TestCase):
    def test_lowering_floor_below_minimum_fails(self):
        with self.assertRaises(check_coverage_floor.CoverageError):
            check_coverage_floor.validate_floors(
                {"admin_app": 40.0, "user_app": 46.0, "nca_shared": 20.0}
            )
        check_coverage_floor.validate_floors(
            {"admin_app": 47.0, "user_app": 46.0, "nca_shared": 25.0}
        )


if __name__ == "__main__":
    unittest.main()
