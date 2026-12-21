# Native platform audit snapshot (A3-42) / dependency pin (A3-37)

`admin_app/` has no tracked `android/`/`ios/` tree; native code is generated
by CI. Since the remaining-items batch, CI publishes snapshot artifacts
(`generated-admin-platform-snapshot`, `generated-platform-snapshot`,
`generated-ios-platform-snapshot`: manifest, Gradle, settings,
MainActivity, Info.plist; never key.properties/google-services.json) and
`scripts/verify_generated_platform.py` fails the build on allowBackup,
cleartext, unexpected exported components/permissions, missing Admin
PostHog meta/icon/MainActivity, half-patched Firebase wiring, or iOS ATS
exceptions beyond the reviewed hosts (Admin: none).

`flutter_inappwebview` is exact-pinned to a beta (see pubspec comment):
Roxie pop-up player depends on it. Do not bump without testing pop-up
playback on Android; move to stable when upstream publishes one compatible
with the pinned Flutter, then re-run detector/pop-up tests.
