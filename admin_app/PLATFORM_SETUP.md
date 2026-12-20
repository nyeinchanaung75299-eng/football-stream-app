# Admin platform setup

The `android/` and `ios/` platform trees are **generated, not checked in**
(they are gitignored; CI regenerates them on every run and applies the
tracked native patches). Web development needs no platform folders:

```bash
cd admin_app
flutter pub get
flutter run -d chrome
```

For a local Android/iOS build, generate only the platform you need, in a
way that cannot overwrite tracked sources:

```bash
cd admin_app
# Preserve any real widget test; flutter create adds a template one.
test -e test/widget_test.dart && cp test/widget_test.dart /tmp/widget_test.dart.bak
flutter create --platforms=android .   # or --platforms=ios
# Remove the template counter test if it was just generated.
grep -q MyApp test/widget_test.dart 2>/dev/null && rm test/widget_test.dart
test -e /tmp/widget_test.dart.bak && cp /tmp/widget_test.dart.bak test/widget_test.dart
python3 ../scripts/configure_gradle_distribution.py android/gradle/wrapper/gradle-wrapper.properties
# Apply the same native patches CI applies (Q2-11/V46), then verify:
python3 ../scripts/configure_admin_android.py .
python3 ../scripts/verify_generated_platform.py admin .
flutter pub get
flutter run
```

Notes:

- Use Flutter 3.50.3, the version pinned in CI.
- Never commit the generated `android/`/`ios/` trees, `key.properties`,
  or any `*.jks`/`*.keystore` file; `.gitignore` and the release-source
  hygiene check reject them.
- Local builds still differ from CI in signing. For release behaviour,
  trust the **Build Android APKs** workflow artifacts, not a local build.
- Admin Web is complete in the repo (`web/` shell, icons, manifest,
  bootstrap); CI no longer generates it with `flutter create` (W-46).
- Checking the generated platform trees into git (with patches applied as
  real files) remains the long-term fix; see `docs/ARCHITECTURE.md`.

## Dependency policy (A-73)

- Caret constraints for stable packages; exact pins only with a comment
  explaining why. `flutter_inappwebview 6.2.0-beta.3` is the one exact
  beta pin (detector + playback frame depend on it) — move to the first
  stable compatible with the CI Flutter pin and re-test detector,
  playback frame and source player before shipping.
- `pubspec.yaml` Flutter floor matches the CI pin (3.50.3). Bump both
  together; do not let local/CI drift.
- Dependabot (repo `.github/dependabot.yml`, owner/CI scope) should cover
  `admin_app` pub updates weekly, grouping patch/minor.

## Native audit checklist (A-88)

Until platform trees are checked in, audit the CI-generated trees after
patches on each release: AndroidManifest permissions (only what the app
uses), `usesCleartextTraffic`, `allowBackup`, exported components,
`nca/default_vpn` EventChannel and APK-inspector MethodChannel handlers,
notification icon/channel, signing config. Record the result in the
release notes; a local build without CI patches is not evidence.
