# Native platform audit snapshot (A3-42) / dependency pin (A3-37)

`admin_app/` has no tracked `android/`/`ios/` tree; native code is generated
by CI. To keep it auditable, each release CI run should publish as artifacts:
generated `AndroidManifest.xml`, `Info.plist`, permission list, and the
VPN EventChannel / APK-inspector patch outputs. Audit those artifacts for
allowBackup, cleartext traffic, and exported components before publishing.

`flutter_inappwebview` is exact-pinned to a beta (see pubspec comment):
Roxie pop-up player depends on it. Do not bump without testing pop-up
playback on Android; move to stable when upstream publishes one compatible
with the pinned Flutter, then re-run detector/pop-up tests.
