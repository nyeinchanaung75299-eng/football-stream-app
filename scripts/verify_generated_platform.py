#!/usr/bin/env python3
"""Verify generated Android/iOS platform trees before building (V46/Q2-11).

Platform trees are generated in CI, so manifest permissions, exported
flags, backup posture and native patch presence were not auditable from
the repo. This asserts them after scripts/configure_*.py ran and prints
a one-line summary; workflows also upload the generated manifest/Gradle
files as a short-lived artifact snapshot for auditability.

Usage: verify_generated_platform.py viewer|admin <app_dir>
"""
import plistlib
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from platform_versions import CLEARTEXT_HOSTS  # noqa: E402

COMMON_PERMISSIONS = (
    "android.permission.INTERNET",
    "android.permission.ACCESS_NETWORK_STATE",
    "android.permission.REQUEST_INSTALL_PACKAGES",
)


def verify(kind: str, app_dir: Path) -> list[str]:
    problems: list[str] = []
    manifest = app_dir / "android/app/src/main/AndroidManifest.xml"
    if not manifest.is_file():
        return [f"{kind}: generated AndroidManifest.xml missing"]
    source = manifest.read_text(encoding="utf-8")
    for permission in COMMON_PERMISSIONS:
        if f'android:name="{permission}"' not in source:
            problems.append(f"{kind}: missing permission {permission}")
    if "@drawable/nca_icon" not in source:
        problems.append(f"{kind}: launcher icon is not @drawable/nca_icon")
    if 'android:allowBackup="true"' in source:
        problems.append(f"{kind}: allowBackup must not be true (V7/V38 exposure)")
    label = "NCA" if kind == "viewer" else "NCA Admin"
    if f'android:label="{label}"' not in source:
        problems.append(f"{kind}: label is not {label!r}")
    if 'android:usesCleartextTraffic="true"' in source:
        problems.append(f"{kind}: usesCleartextTraffic must not be true")
    # Only the launcher activity may be exported; a plugin/template
    # change adding an exported component must fail here, not ship.
    # Viewer also exports its boot receiver (BOOT_COMPLETED needs it).
    # MatchWidgetProvider: APPWIDGET_UPDATE must be exported to receive widget updates.
    exported_ok = ("MainActivity", "KickoffBootReceiver", "MatchWidgetProvider") if kind == "viewer" else ("MainActivity",)
    for tag in re.findall(r"<(?:activity|service|receiver|provider)\b[^>]*>", source):
        if 'android:exported="true"' in tag and not any(
            name in tag for name in exported_ok
        ):
            problems.append(f"{kind}: non-launcher component exported: {tag[:80]}")
    if kind == "viewer":
        for marker in (
            ".NativePlayerActivity",
            ".KickoffReminderReceiver",
            ".MatchWidgetProvider",
            "android.appwidget.action.APPWIDGET_UPDATE",
            "@xml/nca_match_widget_info",
            "android.permission.POST_NOTIFICATIONS",
            ".PlaybackForegroundService",
            'android:foregroundServiceType="mediaPlayback"',
            "android.permission.FOREGROUND_SERVICE_MEDIA_PLAYBACK",
            'android:usesCleartextTraffic="false"',
            "@xml/network_security_config",
        ):
            if marker not in source:
                problems.append(f"viewer: manifest missing {marker}")
        # Native player, reminder receiver and playback service must never be exported.
        for component in ("NativePlayerActivity", "KickoffReminderReceiver", "PlaybackForegroundService"):
            index = source.find(component)
            window = source[index : index + 400] if index >= 0 else ""
            if 'android:exported="false"' not in window:
                problems.append(f"viewer: {component} is not exported=false")
        for name in (
            "MainActivity.kt",
            "NativePlayerActivity.kt",
            "ViewerSystemNotifications.kt",
            "MatchWidgetProvider.kt",
        ):
            path = (
                app_dir
                / "android/app/src/main/kotlin/com/example/football_viewer"
                / name
            )
            if not path.is_file():
                problems.append(f"viewer: native source {name} not copied")
        gradle = app_dir / "android/app/build.gradle.kts"
        if gradle.is_file() and "androidx.media3:media3-exoplayer:" not in gradle.read_text(
            encoding="utf-8"
        ):
            problems.append("viewer: Media3 dependencies not patched into Gradle")
    if kind == "admin":
        # Admin has no FCM/notification surface and no cleartext need:
        # the detector/pop-up player is HTTPS in a WebView.
        if "android.permission.POST_NOTIFICATIONS" in source:
            problems.append("admin: unexpected POST_NOTIFICATIONS permission")
        if "com.posthog.posthog.AUTO_INIT" not in source:
            problems.append("admin: PostHog AUTO_INIT=false meta-data missing")
        icon = app_dir / "android/app/src/main/res/drawable/nca_icon.png"
        if not icon.is_file():
            problems.append("admin: launcher icon drawable not copied")
        main_activity = (
            app_dir
            / "android/app/src/main/kotlin/com/example/football_admin"
            / "MainActivity.kt"
        )
        if not main_activity.is_file():
            problems.append("admin: generated MainActivity.kt missing")
        # Firebase wiring must be complete or absent, never half-patched.
        if (app_dir / "android/app/google-services.json").is_file():
            settings = app_dir / "android/settings.gradle.kts"
            gradle = app_dir / "android/app/build.gradle.kts"
            if not settings.is_file() or "com.google.gms.google-services" not in settings.read_text(encoding="utf-8"):
                problems.append("admin: google-services plugin missing in settings.gradle.kts")
            if not gradle.is_file() or "com.google.gms.google-services" not in gradle.read_text(encoding="utf-8"):
                problems.append("admin: google-services plugin missing in app build.gradle.kts")
    return problems


def verify_ios(app_dir: Path, *, allow_cleartext_hosts: bool) -> list[str]:
    """Generated iOS tree audit (A3-42): ATS posture from Info.plist.

    Viewer allows insecure loads only for the reviewed stream-origin
    hosts (platform_versions.CLEARTEXT_HOSTS); Admin allows none.
    """
    plist_path = app_dir / "ios/Runner/Info.plist"
    if not plist_path.is_file():
        return ["ios: generated Info.plist missing"]
    with plist_path.open("rb") as handle:
        data = plistlib.load(handle)
    problems: list[str] = []
    ats = data.get("NSAppTransportSecurity") or {}
    if ats.get("NSAllowsArbitraryLoads"):
        problems.append("ios: NSAllowsArbitraryLoads must not be true")
    domains = ats.get("NSExceptionDomains") or {}
    allowed = set(CLEARTEXT_HOSTS) if allow_cleartext_hosts else set()
    for host, rules in domains.items():
        if host not in allowed:
            problems.append(f"ios: ATS exception for unreviewed host {host}")
        if isinstance(rules, dict) and rules.get("NSIncludesSubdomains"):
            problems.append(f"ios: ATS exception includes subdomains: {host}")
    if allow_cleartext_hosts:
        for host in CLEARTEXT_HOSTS:
            if host not in domains:
                problems.append(f"ios: ATS exception missing for {host}")
    return problems


if __name__ == "__main__":
    if len(sys.argv) != 3 or sys.argv[1] not in ("viewer", "admin", "ios-viewer", "ios-admin"):
        raise SystemExit(
            "Usage: verify_generated_platform.py viewer|admin|ios-viewer|ios-admin <app_dir>"
        )
    if sys.argv[1].startswith("ios-"):
        found = verify_ios(
            Path(sys.argv[2]), allow_cleartext_hosts=sys.argv[1] == "ios-viewer"
        )
    else:
        found = verify(sys.argv[1], Path(sys.argv[2]))
    for problem in found:
        print(f"FAIL: {problem}")
    if found:
        raise SystemExit(1)
    print(f"OK: generated {sys.argv[1]} Android platform verified.")
