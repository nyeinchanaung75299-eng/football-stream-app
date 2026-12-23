#!/usr/bin/env python3
"""Q2-22: the two apps' shared test fakes must not drift.

`test/support/fakes.dart` is deliberately duplicated in admin_app and
user_app (packages/nca_shared now exists; move fakes there next -- see
docs/QUALITY_GATES.md). Duplication is only safe if the copies stay
byte-identical; this guard fails when one copy is edited without the
other. The mocking standard is these hand-written fakes; do not add
mocktail/mockito unless a concrete test needs generated mocks.
"""
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
COPIES = (
    ROOT / "admin_app" / "test" / "support" / "fakes.dart",
    ROOT / "user_app" / "test" / "support" / "fakes.dart",
)


def main() -> int:
    contents = []
    for path in COPIES:
        if not path.is_file():
            print(f"FAIL: {path.relative_to(ROOT)} is missing (Q2-22).")
            return 1
        contents.append(path.read_bytes())
    if contents[0] != contents[1]:
        print(
            "FAIL: admin_app/test/support/fakes.dart and "
            "user_app/test/support/fakes.dart differ. Edit both copies "
            "identically, or extract a shared package (Q2-22)."
        )
        return 1
    print("OK: test/support/fakes.dart copies are byte-identical.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
