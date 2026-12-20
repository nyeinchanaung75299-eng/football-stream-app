#!/usr/bin/env python3
"""Detect accidentally tracked build/signing files and token patterns (Q2-07).

Reports filenames only, never contents. Firebase client config
(google-services.json, admin_identity.dart) is intentionally tracked:
it is public client configuration, not a credential; the API key in it
is restricted by package/SHA in the Firebase console. Service-role
keys, signing material and personal tokens must always fail.
"""

import re
import subprocess
from pathlib import PurePosixPath

GENERATED = (
    "admin_app/android/", "admin_app/ios/", "user_app/android/", "user_app/ios/",
)
PRIVATE = "customer_profiles/private/"
KEY_HEADER = r"^[[:space:]]*-----BEGIN ((RSA|DSA|EC|OPENSSH|ENCRYPTED) )?PRIVATE KEY-----[[:space:]]*$"
# High-confidence credential shapes (gitleaks runs in security-scan.yml
# for the full rule set; this keeps the PR hygiene gate useful offline).
TOKEN_PATTERNS = (
    r"ghp_[A-Za-z0-9]{20,}",
    r"github_pat_[A-Za-z0-9_]{20,}",
    r"AKIA[0-9A-Z]{16}",
    r"xox[baprs]-[A-Za-z0-9-]{10,}",
    r"sk-ant-[A-Za-z0-9-]{20,}",
    r"AIza[0-9A-Za-z_-]{20,}",
)
# Public Firebase client config: tracked on purpose (see docstring).
TOKEN_ALLOWLIST = (
    "admin_app/firebase/google-services.json",
    "user_app/firebase/google-services.json",
    "admin_app/lib/services/admin_identity.dart",
)


def protected_path(path: str) -> bool:
    name = PurePosixPath(path).name.lower()
    return (
        path.startswith((*GENERATED, PRIVATE))
        or name == "key.properties"
        or name.endswith(
            (".jks", ".keystore", ".service-account.json", ".pem", ".p12",
             ".mobileprovision", ".apk", ".aab")
        )
        or name == "local.properties"
        or path.startswith((".vercel/", "supabase/.temp/"))
        or (name == ".env" or name.startswith(".env.") and name != ".env.example")
    )


def main() -> int:
    tracked = subprocess.check_output(["git", "ls-files", "-z"])
    bad_paths = {
        path for path in tracked.decode(errors="surrogateescape").split("\0")
        if path and protected_path(path)
    }
    for pattern in (KEY_HEADER, *TOKEN_PATTERNS):
        keys = subprocess.run(
            ["git", "grep", "--cached", "-Ilz", "-E", "-e", pattern, "--"],
            stdout=subprocess.PIPE,
            check=False,
        )
        if keys.returncode not in (0, 1):
            raise SystemExit(keys.returncode)
        bad_paths.update(
            path
            for path in keys.stdout.decode(errors="surrogateescape").split("\0")
            if path and path not in TOKEN_ALLOWLIST
        )
    if bad_paths:
        for path in sorted(bad_paths):
            display = re.sub(r"[\x00-\x1f\x7f]", "?", path)
            print(f"Disallowed tracked release file: {display}")
        print("Review the files above without posting their contents. Revoke any committed private key.")
        return 1
    print("Tracked source passes release file hygiene.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
