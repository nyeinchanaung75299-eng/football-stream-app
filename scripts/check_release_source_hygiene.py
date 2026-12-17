#!/usr/bin/env python3
"""Detect accidentally tracked build and signing files without printing secrets."""

import re
import subprocess
from pathlib import PurePosixPath

GENERATED = (
    "admin_app/android/", "admin_app/ios/", "user_app/android/", "user_app/ios/",
)
PRIVATE = "customer_profiles/private/"
KEY_HEADER = r"^[[:space:]]*-----BEGIN ((RSA|DSA|EC|OPENSSH|ENCRYPTED) )?PRIVATE KEY-----[[:space:]]*$"


def protected_path(path: str) -> bool:
    name = PurePosixPath(path).name.lower()
    return (
        path.startswith((*GENERATED, PRIVATE))
        or name == "key.properties"
        or name.endswith((".jks", ".keystore", ".service-account.json"))
        or (name == ".env" or name.startswith(".env.") and name != ".env.example")
    )


def main() -> int:
    tracked = subprocess.check_output(["git", "ls-files", "-z"])
    bad_paths = {
        path for path in tracked.decode(errors="surrogateescape").split("\0")
        if path and protected_path(path)
    }
    keys = subprocess.run(
        ["git", "grep", "--cached", "-Ilz", "-E", "-e", KEY_HEADER, "--"],
        stdout=subprocess.PIPE,
        check=False,
    )
    if keys.returncode not in (0, 1):
        raise SystemExit(keys.returncode)
    bad_paths.update(filter(None, keys.stdout.decode(errors="surrogateescape").split("\0")))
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
