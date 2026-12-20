#!/usr/bin/env python3
"""Patch the generated Admin Android tree (Q2-11).

Replaces the inline Python heredocs in build-apks.yml (Firebase wiring +
manifest/icon patch). Fail-closed anchors throughout. Idempotent so a
re-run on an already patched tree is a no-op.

Usage: configure_admin_android.py <app_dir>   (run from repo root)
"""
import json
import re
import shutil
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from platform_versions import (  # noqa: E402
    FIREBASE_BOM,
    FIREBASE_CRASHLYTICS_PLUGIN,
    GOOGLE_SERVICES_PLUGIN,
)

MANIFEST_MARKER = '<manifest xmlns:android="http://schemas.android.com/apk/res/android">'
PERMISSIONS = (
    "android.permission.INTERNET",
    "android.permission.ACCESS_NETWORK_STATE",
    "android.permission.REQUEST_INSTALL_PACKAGES",
)


def configure_firebase(app_dir: Path) -> None:
    config = app_dir / "firebase/google-services.json"
    if not config.is_file():
        return
    data = json.loads(config.read_text(encoding="utf-8"))
    packages = {
        client.get("client_info", {}).get("android_client_info", {}).get("package_name")
        for client in data.get("client", [])
    }
    if (
        data.get("project_info", {}).get("project_id") != "nca-admin"
        or "com.example.football_admin" not in packages
    ):
        raise SystemExit("Firebase config does not match NCA Admin Android.")
    settings = app_dir / "android/settings.gradle.kts"
    app_gradle = app_dir / "android/app/build.gradle.kts"
    settings_source = settings.read_text(encoding="utf-8")
    app_source = app_gradle.read_text(encoding="utf-8")
    marker = "plugins {"
    android_plugin = 'id("com.android.application")'
    if marker not in settings_source or android_plugin not in app_source:
        raise SystemExit("Expected Flutter Kotlin Gradle plugin blocks.")
    if "com.google.gms.google-services" not in settings_source:
        settings.write_text(
            settings_source.replace(
                marker,
                marker
                + f'\n    id("com.google.gms.google-services") version "{GOOGLE_SERVICES_PLUGIN}" apply false'
                + f'\n    id("com.google.firebase.crashlytics") version "{FIREBASE_CRASHLYTICS_PLUGIN}" apply false',
                1,
            ),
            encoding="utf-8",
        )
    if "com.google.gms.google-services" not in app_source:
        app_gradle.write_text(
            app_source.replace(
                android_plugin,
                android_plugin
                + '\n    id("com.google.gms.google-services")'
                + '\n    id("com.google.firebase.crashlytics")',
                1,
            )
            + "\n\ndependencies {\n"
            + f'    implementation(platform("com.google.firebase:firebase-bom:{FIREBASE_BOM}"))\n'
            + '    implementation("com.google.firebase:firebase-analytics")\n}\n',
            encoding="utf-8",
        )
    shutil.copyfile(config, app_dir / "android/app/google-services.json")


def configure_manifest(app_dir: Path) -> None:
    manifest = app_dir / "android/app/src/main/AndroidManifest.xml"
    source = manifest.read_text(encoding="utf-8")
    if MANIFEST_MARKER not in source:
        raise SystemExit("Admin AndroidManifest.xml marker not found.")
    missing = [
        f'<uses-permission android:name="{name}"/>'
        for name in PERMISSIONS
        if f'android:name="{name}"' not in source
    ]
    if missing:
        source = source.replace(
            MANIFEST_MARKER, MANIFEST_MARKER + "\n    " + "\n    ".join(missing)
        )
    posthog_meta = (
        '        <meta-data android:name="com.posthog.posthog.AUTO_INIT" '
        'android:value="false" />\n'
    )
    if "com.posthog.posthog.AUTO_INIT" not in source:
        if "    </application>" not in source:
            raise SystemExit("Admin manifest has no </application> anchor.")
        source = source.replace("    </application>", posthog_meta + "    </application>")
    source, count = re.subn(
        r'android:label="[^"]+"', 'android:label="NCA Admin"', source, count=1
    )
    if count != 1:
        raise SystemExit("Admin manifest label anchor not found.")
    source = source.replace("@mipmap/ic_launcher", "@drawable/nca_icon")
    if "@drawable/nca_icon" not in source:
        raise SystemExit("Admin manifest icon was not patched.")
    manifest.write_text(source, encoding="utf-8")
    icon = app_dir / "android/app/src/main/res/drawable/nca_icon.png"
    icon.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(app_dir / "assets/nca_icon.png", icon)


def configure(app_dir: Path) -> None:
    configure_firebase(app_dir)
    configure_manifest(app_dir)


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("Usage: configure_admin_android.py <app_dir>")
    configure(Path(sys.argv[1]))
