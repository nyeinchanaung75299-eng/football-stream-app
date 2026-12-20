#!/usr/bin/env python3
"""Verify generated Android platform trees before building (V46/Q2-11).

Platform trees are generated in CI, so manifest permissions, exported
flags, backup posture and native patch presence were not auditable from
the repo. This asserts them after scripts/configure_*.py ran and prints
a one-line summary; workflows also upload the generated manifest/Gradle
files as a short-lived artifact snapshot for auditability.

Usage: verify_generated_platform.py viewer|admin <app_dir>
"""
import sys
from pathlib import Path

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
    if kind == "viewer":
        for marker in (
            ".NativePlayerActivity",
            ".KickoffReminderReceiver",
            "android.permission.POST_NOTIFICATIONS",
            'android:usesCleartextTraffic="false"',
            "@xml/network_security_config",
        ):
            if marker not in source:
                problems.append(f"viewer: manifest missing {marker}")
        # Native player and reminder receiver must never be exported.
        for component in ("NativePlayerActivity", "KickoffReminderReceiver"):
            index = source.find(component)
            window = source[index : index + 400] if index >= 0 else ""
            if 'android:exported="false"' not in window:
                problems.append(f"viewer: {component} is not exported=false")
        for name in (
            "MainActivity.kt",
            "NativePlayerActivity.kt",
            "ViewerSystemNotifications.kt",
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
    return problems


if __name__ == "__main__":
    if len(sys.argv) != 3 or sys.argv[1] not in ("viewer", "admin"):
        raise SystemExit("Usage: verify_generated_platform.py viewer|admin <app_dir>")
    found = verify(sys.argv[1], Path(sys.argv[2]))
    for problem in found:
        print(f"FAIL: {problem}")
    if found:
        raise SystemExit(1)
    print(f"OK: generated {sys.argv[1]} Android platform verified.")
