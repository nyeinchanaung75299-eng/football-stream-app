# GitHub APK builds

Pull requests run Admin and Viewer tests and compile debug APKs through **Verify Admin Stream Detector**. The Viewer job copies the production Kotlin player and notification sources into the generated Android project.

**Build Android V9.8 APKs** creates signed ARM64 Admin and Viewer APKs using the NCA release signing secrets in GitHub Actions. The artifact names are `NCA-Admin-V9.8-Release-APKs` and `NCA-V9.8-Release-APKs`. Open a successful run in GitHub Actions to download them. The artifacts expire after 14 days.

To publish a verified update from `main`, run **Build Android V9.8 APKs** with `publish_update=true`. The workflow checks the package identity, signing certificate, and monotonic version code, then publishes the APKs and SHA-256 manifests together to the `feed` branch. See [Android update signing](docs/android-update-signing.md) for release checks and recovery.

### Release source hygiene

Keep generated Flutter `android/` and `ios/` trees out of the Admin and
Viewer checkout; the build generates them from the Flutter project and the
tracked patch inputs. Run `python3 scripts/check_release_source_hygiene.py`
after staging changes. The pull request check rejects tracked signing files,
private environment files, customer private profiles, and PEM private keys.
It reports filenames only. This guard does not replace credential scanning
or revocation procedures.
