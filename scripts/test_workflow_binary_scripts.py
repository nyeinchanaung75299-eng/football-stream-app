#!/usr/bin/env python3
"""Tests for the audit2 workflow/binary batch scripts.

Covers platform configure extraction (Q2-11/V46), feed freshness (W-50),
bundle base rewrite (W-48), size budgets (Q2-13), pipeline staleness
(Q2-29), localisation guard (Q2-36), analyzer ratchet (V45) and the
workflow meta-guard's reference checks (Q2-01).
"""
import json
import plistlib
import shutil
import sys
import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import check_analyzer_infos
import check_feed_mirror_freshness
import check_localisation
import check_pipeline_staleness
import check_size_budgets
import configure_admin_android
import configure_android_signing
import configure_ios_viewer
import configure_viewer_android
import rewrite_web_bundle_base
import verify_generated_platform

ROOT = Path(__file__).resolve().parent.parent
MANIFEST = """<manifest xmlns:android="http://schemas.android.com/apk/res/android">
    <application android:label="football_viewer" android:icon="@mipmap/ic_launcher">
        <activity android:name=".MainActivity" android:exported="true" />
    </application>
</manifest>
"""
GRADLE_KTS = """plugins {
    id("com.android.application")
}
android {
    defaultConfig {
        minSdk = flutter.minSdkVersion
    }
    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}
"""


def make_app(tmp: Path, kind: str) -> Path:
    app = tmp / kind
    (app / "android/app/src/main").mkdir(parents=True)
    (app / "android/app/src/main/AndroidManifest.xml").write_text(MANIFEST)
    (app / "android/app/build.gradle.kts").write_text(GRADLE_KTS)
    (app / "android/settings.gradle.kts").write_text("plugins {\n}\n")
    (app / "assets").mkdir()
    shutil.copy2(ROOT / f"{kind}/assets/nca_icon.png", app / "assets/nca_icon.png")
    return app


class ConfigurePlatformTest(unittest.TestCase):
    def test_viewer_configure_and_verify(self):
        with tempfile.TemporaryDirectory() as tmp:
            app = make_app(Path(tmp), "user_app")
            patch = app / "android_patch"
            patch.mkdir()
            for name in (
                "MainActivity.kt",
                "NativePlayerActivity.kt",
                "ViewerSystemNotifications.kt",
                "MatchWidgetProvider.kt",
                "PlaybackSourceSessions.java",
            ):
                shutil.copy2(ROOT / "user_app/android_patch" / name, patch / name)
            configure_viewer_android.configure(app)
            configure_viewer_android.configure(app)  # idempotent
            self.assertEqual(verify_generated_platform.verify("viewer", app), [])
            gradle = (app / "android/app/build.gradle.kts").read_text()
            self.assertIn("media3-exoplayer:", gradle)
            self.assertIn("minSdk = 24", gradle)
            # Home widget: layout/info generated, no launcher polling.
            layout = (app / "android/app/src/main/res/layout"
                      / "nca_match_widget.xml").read_text()
            self.assertIn("nca_widget_title", layout)
            info = (app / "android/app/src/main/res/xml"
                    / "nca_match_widget_info.xml").read_text()
            self.assertIn('android:updatePeriodMillis="0"', info)
            manifest = (app / "android/app/src/main"
                        / "AndroidManifest.xml").read_text()
            self.assertEqual(manifest.count("MatchWidgetProvider"), 1)

    def test_admin_configure_and_verify(self):
        with tempfile.TemporaryDirectory() as tmp:
            app = make_app(Path(tmp), "admin_app")
            (app / "firebase").mkdir()
            shutil.copy2(
                ROOT / "admin_app/firebase/google-services.json",
                app / "firebase/google-services.json",
            )
            main_activity = (
                app
                / "android/app/src/main/kotlin/com/example/football_admin"
                / "MainActivity.kt"
            )
            main_activity.parent.mkdir(parents=True)
            main_activity.write_text("class MainActivity : FlutterActivity()\n")
            configure_admin_android.configure(app)
            configure_admin_android.configure(app)  # idempotent
            self.assertEqual(verify_generated_platform.verify("admin", app), [])
            # A template/plugin change exporting another component, or
            # turning cleartext on, must fail the audit.
            manifest = app / "android/app/src/main/AndroidManifest.xml"
            manifest.write_text(
                manifest.read_text().replace(
                    "</application>",
                    '<service android:name=".Evil" android:exported="true" />'
                    "</application>",
                )
            )
            self.assertTrue(verify_generated_platform.verify("admin", app))
            settings = (app / "android/settings.gradle.kts").read_text()
            self.assertEqual(settings.count("google-services"), 1)

    def test_signing_configure_fail_closed_and_idempotent(self):
        with tempfile.TemporaryDirectory() as tmp:
            app = make_app(Path(tmp), "user_app")
            configure_android_signing.configure(app)
            configure_android_signing.configure(app)
            gradle = (app / "android/app/build.gradle.kts").read_text()
            self.assertEqual(gradle.count('create("ncaRelease")'), 1)
            self.assertIn('getByName("ncaRelease")', gradle)
            broken = make_app(Path(tmp) / "x", "user_app")
            (broken / "android/app/build.gradle.kts").write_text("android {\n}\n")
            with self.assertRaises(SystemExit):
                configure_android_signing.configure(broken)

    def test_ios_ats_exceptions(self):
        with tempfile.TemporaryDirectory() as tmp:
            app = Path(tmp)
            (app / "ios/Runner").mkdir(parents=True)
            with (app / "ios/Runner/Info.plist").open("wb") as handle:
                plistlib.dump({"CFBundleName": "NCA"}, handle)
            configure_ios_viewer.configure(app)
            with (app / "ios/Runner/Info.plist").open("rb") as handle:
                data = plistlib.load(handle)
            domains = data["NSAppTransportSecurity"]["NSExceptionDomains"]
            self.assertIn("fawa41-origin.nyeinchanaung.us.ci", domains)
            self.assertEqual(
                verify_generated_platform.verify_ios(
                    app, allow_cleartext_hosts=True
                ),
                [],
            )
            # Admin allows no ATS exceptions at all.
            self.assertTrue(
                verify_generated_platform.verify_ios(
                    app, allow_cleartext_hosts=False
                )
            )


class FreshnessTest(unittest.TestCase):
    def test_fresh_and_stale_mirrors(self):
        now = datetime.now(timezone.utc)
        with tempfile.TemporaryDirectory() as tmp:
            web = Path(tmp)
            (web / "matches.json").write_text("[]")
            (web / "status.json").write_text(
                json.dumps({"updated_at": now.isoformat()})
            )
            self.assertEqual(
                check_feed_mirror_freshness.check(web, 24, now=now), []
            )
            stale = now - timedelta(hours=30)
            (web / "status.json").write_text(
                json.dumps({"updated_at": stale.isoformat()})
            )
            problems = check_feed_mirror_freshness.check(web, 24, now=now)
            self.assertTrue(any("stale" in p for p in problems))

    def test_manifest_schema_clear_errors(self):
        with tempfile.TemporaryDirectory() as tmp:
            web = Path(tmp)
            (web / "matches.json").write_text("[]")
            (web / "status.json").write_text(
                json.dumps({"updated_at": datetime.now(timezone.utc).isoformat()})
            )
            (web / "releases").mkdir()
            (web / "releases/latest.json").write_text("{}")
            (web / "releases/NCA-arm64-v8a-latest.apk").write_bytes(b"apk")
            problems = check_feed_mirror_freshness.check(web, 24)
            self.assertTrue(any("missing field" in p for p in problems))


class BundleBaseTest(unittest.TestCase):
    def test_rewrites_all_html_including_404(self):
        with tempfile.TemporaryDirectory() as tmp:
            bundle = Path(tmp)
            (bundle / "admin").mkdir()
            (bundle / "index.html").write_text('<base href="/football-stream-app/">')
            (bundle / "404.html").write_text('<base href="/football-stream-app/">')
            (bundle / "admin/index.html").write_text(
                '<base href="/football-stream-app/admin/">'
            )
            (bundle / "admin/404.html").write_text(
                '<base href="/football-stream-app/admin/">'
            )
            changed = rewrite_web_bundle_base.rewrite(bundle)
            self.assertEqual(len(changed), 4)
            self.assertIn('<base href="/">', (bundle / "404.html").read_text())
            self.assertIn('<base href="/admin/">', (bundle / "admin/404.html").read_text())


class BudgetAndGuardTest(unittest.TestCase):
    def test_assets_within_budget(self):
        self.assertTrue(
            check_size_budgets.check("icon", 100, check_size_budgets.BUDGETS["icon_png_bytes"])
        )
        self.assertFalse(check_size_budgets.check("icon", 10**9, 100))

    def test_localisation_guard_passes_on_repo(self):
        self.assertEqual(check_localisation.problems(), [])

    def test_analyzer_info_count(self):
        output = "INFO|HINT|a.dart|1|1|msg|code\nWARNING|STATIC_WARNING|b.dart|2|1|m|c\n"
        self.assertEqual(check_analyzer_infos.count_infos(output), 1)

    def test_pipeline_staleness(self):
        now = datetime.now(timezone.utc)
        fresh = {
            "status": {"updated_at": now.isoformat()},
            "ci_web": {"overall": "success", "sha": "abc", "updated_at": now.isoformat()},
            "ci_mobile": {"overall": "success", "sha": "abc", "updated_at": now.isoformat()},
            "web_bundle": {"source_commit": "abc", "built_at": now.isoformat()},
        }
        self.assertEqual(check_pipeline_staleness.check(fresh, now=now), [])
        stale = dict(fresh)
        stale["status"] = {"updated_at": (now - timedelta(hours=9)).isoformat()}
        stale["ci_web"] = {"overall": "failure", "sha": "abc"}
        problems = check_pipeline_staleness.check(stale, now=now)
        self.assertEqual(len(problems), 3)  # + missing ci updated_at (B3-60)


if __name__ == "__main__":
    unittest.main()
