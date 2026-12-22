# Release APK build

Production releases are built and published by GitHub Actions, not by a
local `flutter build`:

- **Build Android APKs** (`.github/workflows/build-apks.yml`) builds signed
  ARM64 Admin and Viewer release APKs. Pull requests run it as a
  build/verify check only; publishing requires a manual run on `main`
  with `publish_update=true` (or `publish_admin_only=true`), or a `main`
  push whose commit **subject starts with** `[publish-update]` /
  `[publish-admin-only]` (anchored so quoted tokens in merge/revert
  bodies cannot publish).
- Before anything is published, the workflow verifies package identity,
  the signing certificate fingerprint, monotonic versionCode and the
  previous release manifest (`scripts/verify_android_update_signing.py`;
  see [Android update signing](docs/android-update-signing.md)).
  Debug-signed or fallback builds are never published as updates.
- Published APKs and SHA-256 manifests go to the `feed` branch, which is
  the in-app updater source. Workflow artifacts
  (`NCA-Admin-Release-APKs`, `NCA-Viewer-Release-APKs`) expire after
  14 days and are not the distribution channel.
- Versions come from each app's `pubspec.yaml`; see
  [CHANGELOG.md](CHANGELOG.md) for the versioning policy and
  [GITHUB_BUILD.md](GITHUB_BUILD.md) for operator steps.

Local `flutter build apk --release --target-platform android-arm64` is only for personal
testing with your own signing key; never distribute such a build as an
update, because its signature will not match the published app.

If the build workflow is ever recreated and `GITHUB_RUN_NUMBER` resets,
versionCodes would go backwards and the signing gate will block
publishing: bump the `42000` base in `scripts/version_code.py` (`BASE = 42000`) (40000 + 2000 arm64
split-ABI offset compensation, Q3-10/Q3-36; pubspec `+build` numbers
are ignored by CI, versionCode = max(42000 + GITHUB_RUN_NUMBER, last_published + 1) via scripts/version_code.py) above the last
published versionCode before the next publish, and record the change
here. Published versions are tagged `viewer-v<version>` /
`admin-v<version>`; release manifests carry `source_commit` and
`signing_cert_sha256`, and are Ed25519-signed when the manifest
signing key is provisioned (docs/BACKEND_OPS_CHECKLIST.md).
