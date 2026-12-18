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
flutter pub get
flutter run
```

Notes:

- Use Flutter 3.50.3, the version pinned in CI.
- Never commit the generated `android/`/`ios/` trees, `key.properties`,
  or any `*.jks`/`*.keystore` file; `.gitignore` and the release-source
  hygiene check reject them.
- Local builds do not include every CI patch (signing, notification icon,
  native player wiring). For release behaviour, trust the
  **Build Android APKs** workflow artifacts, not a local build.
- Checking the generated platform trees into git (with patches applied as
  real files) remains the long-term fix; see `docs/ARCHITECTURE.md`.
