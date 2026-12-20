#!/usr/bin/env python3
"""Single source for native platform dependency versions (Q2-11).

Generated Android/iOS trees are patched by scripts/configure_*.py; every
version literal those patches inject lives here so a bump is one edit,
not a grep across workflows. Toolchain pins (Flutter/Node/Python/Java)
stay in the workflows and docs/QUALITY_GATES.md.
"""

MEDIA3_VERSION = "1.4.1"
MEDIA3_ARTIFACTS = (
    "media3-exoplayer",
    "media3-exoplayer-hls",
    "media3-exoplayer-dash",
    "media3-ui",
)
GOOGLE_SERVICES_PLUGIN = "4.6.0"
FIREBASE_CRASHLYTICS_PLUGIN = "3.0.6"
FIREBASE_BOM = "35.2.0"
VIEWER_MIN_SDK = 24
# Hosts allowed cleartext HTTP for stream origins (Viewer network config
# and iOS ATS exceptions must stay in sync).
CLEARTEXT_HOSTS = (
    "fawa41-origin.nyeinchanaung.us.ci",
    "fawa44-origin.nyeinchanaung.us.ci",
    "fawa55-origin.nyeinchanaung.us.ci",
    "fawa59-origin.nyeinchanaung.us.ci",
)
CLEARTEXT_IPS = ("193.47.62.41", "193.47.62.44", "193.47.62.55", "193.47.62.59")
