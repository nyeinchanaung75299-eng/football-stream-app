#!/usr/bin/env python3
"""Patch the generated Viewer Android tree (Q2-11/V46).

Replaces the inline heredocs in build-apks.yml and the smaller PR-compile
copy in verify-apps.yml, so PR verify compiles exactly
the native patch set release builds use. Fail-closed anchors; idempotent.

Usage: configure_viewer_android.py <app_dir>   (run from repo root)
"""
import re
import shutil
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from platform_versions import (  # noqa: E402
    CLEARTEXT_HOSTS,
    CLEARTEXT_IPS,
    MEDIA3_ARTIFACTS,
    MEDIA3_VERSION,
    VIEWER_MIN_SDK,
)

MANIFEST_MARKER = '<manifest xmlns:android="http://schemas.android.com/apk/res/android">'
# Home-screen widget (MatchWidgetProvider): layout + provider info are
# generated here because the Android tree itself is generated in CI.
WIDGET_LAYOUT = """<?xml version="1.0" encoding="utf-8"?>
<LinearLayout xmlns:android="http://schemas.android.com/apk/res/android"
    android:id="@+id/nca_widget_root"
    android:layout_width="match_parent"
    android:layout_height="match_parent"
    android:orientation="vertical"
    android:gravity="center_vertical"
    android:padding="12dp"
    android:background="#12181C">
    <TextView
        android:id="@+id/nca_widget_title"
        android:layout_width="match_parent"
        android:layout_height="wrap_content"
        android:maxLines="2"
        android:ellipsize="end"
        android:text="NCA Football"
        android:textColor="#FFFFFF"
        android:textSize="15sp"
        android:textStyle="bold" />
    <TextView
        android:id="@+id/nca_widget_subtitle"
        android:layout_width="match_parent"
        android:layout_height="wrap_content"
        android:maxLines="1"
        android:ellipsize="end"
        android:text="Tap to open live matches"
        android:textColor="#47E59E"
        android:textSize="12sp" />
</LinearLayout>
"""
# updatePeriodMillis=0: the widget never polls; the app pushes new text
# when it loads matches (no network/Vercel/KV cost from the launcher).
WIDGET_INFO = """<?xml version="1.0" encoding="utf-8"?>
<appwidget-provider xmlns:android="http://schemas.android.com/apk/res/android"
    android:minWidth="180dp"
    android:minHeight="56dp"
    android:targetCellWidth="4"
    android:targetCellHeight="1"
    android:updatePeriodMillis="0"
    android:initialLayout="@layout/nca_match_widget"
    android:resizeMode="horizontal|vertical"
    android:widgetCategory="home_screen"
    android:description="@string/nca_widget_description" />
"""
WIDGET_STRINGS = """<?xml version="1.0" encoding="utf-8"?>
<resources>
    <string name="nca_widget_description">Live and next football match</string>
</resources>
"""

PERMISSIONS = (
    "android.permission.INTERNET",
    "android.permission.ACCESS_NETWORK_STATE",
    "android.permission.REQUEST_INSTALL_PACKAGES",
    "android.permission.POST_NOTIFICATIONS",
    "android.permission.RECEIVE_BOOT_COMPLETED",
    # V-33: mediaPlayback foreground service for background play.
    "android.permission.FOREGROUND_SERVICE",
    "android.permission.FOREGROUND_SERVICE_MEDIA_PLAYBACK",
)


def configure_manifest(app_dir: Path) -> None:
    manifest = app_dir / "android/app/src/main/AndroidManifest.xml"
    source = manifest.read_text(encoding="utf-8")
    if MANIFEST_MARKER not in source:
        raise SystemExit("Viewer AndroidManifest.xml marker not found.")
    if "    </application>" not in source:
        raise SystemExit("Viewer manifest has no </application> anchor.")
    missing = [
        f'<uses-permission android:name="{name}"/>'
        for name in PERMISSIONS
        if f'android:name="{name}"' not in source
    ]
    if missing:
        source = source.replace(
            MANIFEST_MARKER, MANIFEST_MARKER + "\n    " + "\n    ".join(missing)
        )
    activity = (
        '        <activity android:name=".NativePlayerActivity" '
        'android:screenOrientation="unspecified" '
        'android:configChanges="orientation|screenSize|keyboardHidden" '
        'android:exported="false" android:theme="@style/LaunchTheme" />\n'
    )
    if "NativePlayerActivity" not in source:
        source = source.replace("    </application>", activity + "    </application>")
    service = (
        '        <service android:name=".PlaybackForegroundService" '
        'android:exported="false" '
        'android:foregroundServiceType="mediaPlayback" />\n'
    )
    if "PlaybackForegroundService" not in source:
        source = source.replace("    </application>", service + "    </application>")
    reminder = '        <receiver android:name=".KickoffReminderReceiver" android:exported="false" />\n'
    if "KickoffReminderReceiver" not in source:
        source = source.replace("    </application>", reminder + "    </application>")
    boot = (
        '        <receiver android:name=".KickoffBootReceiver" android:exported="true">\n'
        '            <intent-filter>\n'
        '                <action android:name="android.intent.action.BOOT_COMPLETED" />\n'
        '            </intent-filter>\n'
        '        </receiver>\n'
    )
    if "KickoffBootReceiver" not in source:
        source = source.replace("    </application>", boot + "    </application>")
    widget = (
        '        <receiver android:name=".MatchWidgetProvider" '
        'android:exported="true" android:label="NCA Match">\n'
        '            <intent-filter>\n'
        '                <action android:name="android.appwidget.action.APPWIDGET_UPDATE" />\n'
        '            </intent-filter>\n'
        '            <meta-data android:name="android.appwidget.provider" '
        'android:resource="@xml/nca_match_widget_info" />\n'
        '        </receiver>\n'
    )
    if "MatchWidgetProvider" not in source:
        source = source.replace("    </application>", widget + "    </application>")
    notification_meta = (
        '    <meta-data android:name="com.google.firebase.messaging.'
        'default_notification_channel_id" android:value="nca_viewer_announcements" />\n'
        '    <meta-data android:name="com.google.firebase.messaging.'
        'default_notification_icon" android:resource="@drawable/nca_icon" />\n'
    )
    if "com.google.firebase.messaging.default_notification_channel_id" not in source:
        source = source.replace(
            "    </application>", notification_meta + "    </application>"
        )
    posthog_meta = (
        '        <meta-data android:name="com.posthog.posthog.AUTO_INIT" '
        'android:value="false" />\n'
    )
    if "com.posthog.posthog.AUTO_INIT" not in source:
        source = source.replace("    </application>", posthog_meta + "    </application>")
    source, count = re.subn(r'android:label="[^"]+"', 'android:label="NCA"', source, count=1)
    if count != 1:
        raise SystemExit("Viewer manifest label anchor not found.")
    if "android:usesCleartextTraffic=" not in source:
        if "<application" not in source:
            raise SystemExit("Viewer manifest has no <application anchor.")
        source = source.replace(
            "<application",
            '<application android:usesCleartextTraffic="false" '
            'android:networkSecurityConfig="@xml/network_security_config"',
            1,
        )
    elif "android:networkSecurityConfig=" not in source:
        source = source.replace(
            "<application",
            '<application android:networkSecurityConfig="@xml/network_security_config"',
            1,
        )
    source = source.replace("@mipmap/ic_launcher", "@drawable/nca_icon")
    if "@drawable/nca_icon" not in source:
        raise SystemExit("Viewer manifest icon was not patched.")
    manifest.write_text(source, encoding="utf-8")

    network = app_dir / "android/app/src/main/res/xml/network_security_config.xml"
    network.parent.mkdir(parents=True, exist_ok=True)
    domains = "\n".join(
        f'        <domain includeSubdomains="false">{host}</domain>'
        for host in (*CLEARTEXT_HOSTS, *CLEARTEXT_IPS)
    )
    network.write_text(
        '<?xml version="1.0" encoding="utf-8"?>\n'
        "<network-security-config>\n"
        '    <base-config cleartextTrafficPermitted="false" />\n'
        '    <domain-config cleartextTrafficPermitted="true">\n'
        f"{domains}\n"
        "    </domain-config>\n"
        "</network-security-config>\n",
        encoding="utf-8",
    )
    res = app_dir / "android/app/src/main/res"
    (res / "layout").mkdir(parents=True, exist_ok=True)
    (res / "layout/nca_match_widget.xml").write_text(WIDGET_LAYOUT, encoding="utf-8")
    (res / "xml").mkdir(parents=True, exist_ok=True)
    (res / "xml/nca_match_widget_info.xml").write_text(WIDGET_INFO, encoding="utf-8")
    (res / "values").mkdir(parents=True, exist_ok=True)
    (res / "values/nca_widget_strings.xml").write_text(WIDGET_STRINGS, encoding="utf-8")
    icon = app_dir / "android/app/src/main/res/drawable/nca_icon.png"
    icon.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(app_dir / "assets/nca_icon.png", icon)


def configure_gradle(app_dir: Path) -> None:
    kotlin_gradle = app_dir / "android/app/build.gradle.kts"
    if kotlin_gradle.exists():
        source = kotlin_gradle.read_text(encoding="utf-8")
        source = source.replace(
            "minSdk = flutter.minSdkVersion", f"minSdk = {VIEWER_MIN_SDK}"
        )
        if f"minSdk = {VIEWER_MIN_SDK}" not in source:
            raise SystemExit("Viewer minSdk anchor not found in build.gradle.kts.")
        if "androidx.media3:media3-exoplayer:" not in source:
            deps = "\n".join(
                f'    implementation("androidx.media3:{artifact}:{MEDIA3_VERSION}")'
                for artifact in MEDIA3_ARTIFACTS
            )
            source += f"\n\ndependencies {{\n{deps}\n}}\n"
        kotlin_gradle.write_text(source, encoding="utf-8")
        return
    groovy_gradle = app_dir / "android/app/build.gradle"
    if not groovy_gradle.exists():
        raise SystemExit("No Viewer Gradle build file was generated.")
    source = groovy_gradle.read_text(encoding="utf-8")
    source = source.replace(
        "minSdkVersion flutter.minSdkVersion", f"minSdkVersion {VIEWER_MIN_SDK}"
    )
    if f"minSdkVersion {VIEWER_MIN_SDK}" not in source:
        raise SystemExit("Viewer minSdk anchor not found in build.gradle.")
    if "androidx.media3:media3-exoplayer:" not in source:
        deps = "\n".join(
            f'    implementation "androidx.media3:{artifact}:{MEDIA3_VERSION}"'
            for artifact in MEDIA3_ARTIFACTS
        )
        source += f"\n\ndependencies {{\n{deps}\n}}\n"
    groovy_gradle.write_text(source, encoding="utf-8")


def copy_native_sources(app_dir: Path) -> None:
    patch_dir = app_dir / "android_patch"
    kotlin_dest = app_dir / "android/app/src/main/kotlin/com/example/football_viewer"
    kotlin_dest.mkdir(parents=True, exist_ok=True)
    for name in ("MainActivity.kt", "NativePlayerActivity.kt", "ViewerSystemNotifications.kt", "MatchWidgetProvider.kt"):
        source = patch_dir / name
        if not source.is_file():
            raise SystemExit(f"Missing native patch source {source}.")
        shutil.copy2(source, kotlin_dest / name)
    java_dest = app_dir / "android/app/src/main/java/com/example/football_viewer"
    java_dest.mkdir(parents=True, exist_ok=True)
    shutil.copy2(
        patch_dir / "PlaybackSourceSessions.java",
        java_dest / "PlaybackSourceSessions.java",
    )


def configure(app_dir: Path) -> None:
    configure_manifest(app_dir)
    configure_gradle(app_dir)
    copy_native_sources(app_dir)


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("Usage: configure_viewer_android.py <app_dir>")
    configure(Path(sys.argv[1]))
