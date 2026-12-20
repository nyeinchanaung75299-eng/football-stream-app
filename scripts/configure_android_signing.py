#!/usr/bin/env python3
"""Apply the ncaRelease signing config to a generated Android tree (Q2-11).

Extracted from the inline heredocs in build-apks.yml (Admin and Viewer
copies were identical). Fail-closed: every anchor must be present and
every replacement verified, so a Flutter template change breaks CI
loudly instead of silently shipping a debug-signed release.

Usage: configure_android_signing.py <app_dir>
The keystore/key.properties themselves are written by the workflow step
that holds the secrets, after tests have run (Q2-03).
"""
import sys
from pathlib import Path


def configure(app_dir: Path) -> None:
    gradle = app_dir / "android/app/build.gradle.kts"
    if not gradle.exists():
        raise SystemExit("Expected Kotlin Gradle build file was not generated.")
    source = gradle.read_text(encoding="utf-8")
    if "val ncaKeystoreProperties = Properties()" not in source:
        imports = "import java.io.FileInputStream\nimport java.util.Properties\n\n"
        properties = (
            "val ncaKeystoreProperties = Properties()\n"
            'val ncaKeystorePropertiesFile = rootProject.file("key.properties")\n'
            "if (ncaKeystorePropertiesFile.exists()) {\n"
            "    ncaKeystoreProperties.load(FileInputStream(ncaKeystorePropertiesFile))\n"
            "}\n\n"
        )
        if "plugins {" not in source or "android {" not in source:
            raise SystemExit("Expected Flutter Gradle template blocks were not found.")
        # Gradle requires plugins before arbitrary declarations/blocks.
        source = imports + source.replace("android {", properties + "android {", 1)
    if 'create("ncaRelease")' not in source:
        signing = (
            "    signingConfigs {\n"
            '        create("ncaRelease") {\n'
            '            keyAlias = ncaKeystoreProperties["keyAlias"] as String\n'
            '            keyPassword = ncaKeystoreProperties["keyPassword"] as String\n'
            '            storeFile = file(ncaKeystoreProperties["storeFile"] as String)\n'
            '            storePassword = ncaKeystoreProperties["storePassword"] as String\n'
            "        }\n"
            "    }\n\n"
        )
        if "    buildTypes {" not in source:
            raise SystemExit("Expected Flutter Gradle buildTypes block was not found.")
        source = source.replace("    buildTypes {", signing + "    buildTypes {", 1)
    source = source.replace(
        'signingConfig = signingConfigs.getByName("debug")',
        'signingConfig = signingConfigs.getByName("ncaRelease")',
    )
    if 'signingConfig = signingConfigs.getByName("ncaRelease")' not in source:
        raise SystemExit("Release signing configuration was not applied.")
    gradle.write_text(source, encoding="utf-8")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("Usage: configure_android_signing.py <app_dir>")
    configure(Path(sys.argv[1]))
