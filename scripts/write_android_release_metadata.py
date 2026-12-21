#!/usr/bin/env python3
"""Write updater manifests using verified APK versionCodes, including ABI offsets."""
from __future__ import annotations

import argparse
import datetime
import hashlib
import json
import os
from pathlib import Path
import re

from verify_android_update_signing import RELEASE_BASE, RELEASES, apk_identity

RELEASE_NOTES = {
    ('Viewer', '9.8.32'): 'Faster startup and loading, clearer Myanmar text, better playback recovery with retry and line choice, and safer notifications.',
    ('Admin', '2.5.52'): 'Safer publishing with test-send and undo, clearer dashboard counts, inline form errors, and easier search and pagination.',
    ('Viewer', '9.8.31'): 'Clearer playback recovery and buffering, plus more accurate Myanmar channel searches.',
    ('Admin', '2.5.51'): 'Review notification recipients and kickoff times before publishing, with safer match and line editing.',
    ('Viewer', '9.8.30'): 'Restored the NCA notification logo and line-picker text. Removed the test device code from Viewer settings.',
    ('Admin', '2.5.50'): 'Removed the test controls and moved sent reports into a collapsible Notification history section.',
    ('Viewer', '9.8.29'): 'System notifications with images and smaller text in the line picker.',
    ('Admin', '2.5.49'): 'Firebase Admin verification, viewer activity by version, and notification images.',
    ('Viewer', '9.8.25'): 'Video uses the reachable playback route sooner. The Live menu adds Combat Sports and Contact Telegram.',
    ('Admin', '2.5.43'): 'Admin sign-in uses Firebase on Android and Web.',
    ('Admin', '2.5.45'): 'CricHD Watch links open in Stream Detector.',
    ('Viewer', '9.8.26'): 'New NCA icon, Viewer announcements, clearer line status and APK installation checks.',
    ('Admin', '2.5.46'): 'New Admin icon, bulk live-line editing, activity history, notifications and APK checks.',
    ('Viewer', '9.8.27'): 'Viewer activity updates more often when you open or return to NCA.',
    ('Admin', '2.5.47'): 'See active Viewer installations and their latest recorded activity above notification tools.',
    ('Viewer', '9.8.28'): 'Cleaner live-link list without Video not tested captions.',
    ('Admin', '2.5.48'): 'Simpler live-link editing, shorter server forms and a matching Viewer Notifications card.',
}


def release_metadata(label: str, apk: Path, version: str, *, apksigner: str, aapt: str) -> dict:
    if not re.fullmatch(r'\d+\.\d+\.\d+', version):
        raise ValueError('A numeric release version is required.')
    _, actual_code, cert_digest = apk_identity(apk, apksigner=apksigner, aapt=aapt)
    payload = apk.read_bytes()
    if not payload:
        raise ValueError('The release APK is empty.')
    data = {
        'version_name': version,
        # Flutter split-per-ABI may add 2000 to the input --build-number.
        # The installed PackageInfo buildNumber is the actual APK versionCode.
        'build_number': actual_code,
        'apk_url': RELEASE_BASE + RELEASES[label][1],
        'abi': 'arm64-v8a',
        'sha256': hashlib.sha256(payload).hexdigest(),
        'size_bytes': len(payload),
        'mandatory': False,
        # T9/Q2-15: bind manifest to the APK signing certificate and the
        # source commit so the Telegram bot can pin the cert and auditors
        # can trace APK -> commit without feed archaeology.
        'signing_cert_sha256': cert_digest,
        'source_commit': os.environ.get('GITHUB_SHA', ''),
        # T3-31: freshness for bot rollback/staleness checks.
        'published_at': datetime.datetime.now(datetime.timezone.utc).isoformat(),
        'notes': RELEASE_NOTES.get((label, version), f'NCA {label} {version} update.'),
    }
    if label == 'Admin':
        data['app'] = 'nca_admin'
    return data


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output-dir', type=Path, required=True)
    parser.add_argument('--viewer-apk', type=Path, required=True)
    parser.add_argument('--admin-apk', type=Path, required=True)
    parser.add_argument('--viewer-version', required=True)
    parser.add_argument('--admin-version', required=True)
    parser.add_argument('--apksigner', required=True)
    parser.add_argument('--aapt', required=True)
    args = parser.parse_args()
    rows = {
        label: release_metadata(label, apk, version, apksigner=args.apksigner, aapt=args.aapt)
        for label, apk, version in [('Viewer', args.viewer_apk, args.viewer_version),
                                    ('Admin', args.admin_apk, args.admin_version)]
    }
    args.output_dir.mkdir(parents=True, exist_ok=True)
    for label, data in rows.items():
        (args.output_dir / RELEASES[label][0]).write_text(json.dumps(data, separators=(',', ':')), encoding='utf-8')
        print(f"{label} updater manifest: actual APK versionCode {data['build_number']}")


if __name__ == '__main__':
    main()
