#!/usr/bin/env python3
import subprocess
import tempfile
import unittest
from pathlib import Path

from check_release_source_hygiene import protected_path


class ReleaseSourceHygieneTest(unittest.TestCase):
    def test_blocks_generated_platforms_and_secret_paths(self):
        for path in (
            ".env", "nested/.env.local", "encrypt/signing.JKS",
            "user_app/key.properties", "keys/release.service-account.json",
            "customer_profiles/private/demo.json",
            "admin_app/android/app/build.gradle", "user_app/ios/Podfile",
        ):
            with self.subTest(path=path):
                self.assertTrue(protected_path(path))

    def test_preserves_templates_and_native_patch_files(self):
        for path in (
            ".env.example", "user_app/android_patch/NativePlayerActivity.kt",
            "user_app/firebase/README.md", "customer_profiles/demo-a.json",
        ):
            with self.subTest(path=path):
                self.assertFalse(protected_path(path))

    def test_checks_tracked_content_without_printing_private_key(self):
        guard = Path(__file__).resolve().with_name("check_release_source_hygiene.py")
        with tempfile.TemporaryDirectory() as tmp:
            subprocess.run(["git", "init", "-q"], cwd=tmp, check=True)
            (Path(tmp) / "document.txt").write_text(
                "-----BEGIN " + "PRIVATE KEY-----\n"
                "example-key-value-do-not-print\n",
                encoding="utf-8",
            )
            subprocess.run(["git", "add", "document.txt"], cwd=tmp, check=True)
            out = subprocess.run(
                ["python3", str(guard)], cwd=tmp, capture_output=True, text=True,
            )
        self.assertEqual(out.returncode, 1)
        self.assertIn("document.txt", out.stdout)
        self.assertNotIn("example-key-value-do-not-print", out.stdout)
        self.assertNotIn("BEGIN PRIVATE KEY", out.stdout)


if __name__ == "__main__":
    unittest.main()
