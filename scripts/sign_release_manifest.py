#!/usr/bin/env python3
"""Detached Ed25519 signature for release manifests (T9).

The Telegram bot distributes APKs whose SHA-256 comes from the same feed
branch as the APK, so the hash only proves internal consistency. Signing
the manifest with a CI-secret key lets the bot verify provenance with a
public key pinned in its environment (NCA_RELEASE_MANIFEST_PUBLIC_KEY),
independent of feed contents.

Key setup (owner, once): see docs/BACKEND_OPS_CHECKLIST.md.
  openssl genpkey -algorithm ed25519 -out manifest-signing.pem
  # private key -> GitHub Actions secret NCA_MANIFEST_SIGNING_KEY (PEM)
  # public key  -> Supabase function env NCA_RELEASE_MANIFEST_PUBLIC_KEY
  #                (base64 SPKI DER, printed by --print-public-key)

Usage:
  sign_release_manifest.py <manifest.json> [<manifest.json>...]
  sign_release_manifest.py --status   # configured / not configured
Writes <manifest>.sig (base64) beside each manifest. If the signing key
env var is absent, exits 0 with a warning so publishes are not blocked
before the owner provisions the key; the bot caption stays softened
until verification is actually configured. Once the owner provisions
it, set NCA_REQUIRE_MANIFEST_SIGNING=1 (or pass --require) in the
publish workflows so a missing key fails closed instead of silently
publishing unsigned again (checklist #75). The key value is never
printed.
"""
import base64
import os
import subprocess
import sys
import tempfile
from pathlib import Path


def sign(manifest: Path, private_pem: str) -> Path:
    with tempfile.TemporaryDirectory() as tmp:
        key = Path(tmp) / "key.pem"
        key.write_text(private_pem, encoding="utf-8")
        key.chmod(0o600)
        signature = Path(tmp) / "sig.bin"
        subprocess.run(
            [
                "openssl", "pkeyutl", "-sign", "-rawin",
                "-inkey", str(key), "-in", str(manifest), "-out", str(signature),
            ],
            check=True,
        )
        encoded = base64.b64encode(signature.read_bytes()).decode("ascii")
    target = manifest.with_suffix(manifest.suffix + ".sig")
    target.write_text(encoded + "\n", encoding="utf-8")
    return target


def print_public_key(private_pem: str) -> str:
    with tempfile.TemporaryDirectory() as tmp:
        key = Path(tmp) / "key.pem"
        key.write_text(private_pem, encoding="utf-8")
        key.chmod(0o600)
        der = subprocess.run(
            ["openssl", "pkey", "-in", str(key), "-pubout", "-outform", "DER"],
            check=True, capture_output=True,
        ).stdout
    return base64.b64encode(der).decode("ascii")


if __name__ == "__main__":
    private = os.environ.get("NCA_MANIFEST_SIGNING_KEY", "").strip()
    if "--status" in sys.argv:
        print("NCA_MANIFEST_SIGNING_KEY: "
              + ("configured" if private else "not configured"))
        raise SystemExit(0 if private else 3)
    if "--print-public-key" in sys.argv:
        if not private:
            raise SystemExit("NCA_MANIFEST_SIGNING_KEY is not set")
        print(print_public_key(private))
        raise SystemExit(0)
    manifests = [Path(arg) for arg in sys.argv[1:] if not arg.startswith("--")]
    if not manifests:
        raise SystemExit("Usage: sign_release_manifest.py <manifest.json>...")
    if not private:
        required = "--require" in sys.argv or os.environ.get(
            "NCA_REQUIRE_MANIFEST_SIGNING", "").strip() == "1"
        print(
            ("::error::" if required else "::warning::")
            + "NCA_MANIFEST_SIGNING_KEY not configured; release "
            "manifests are unsigned (T9). Provision the key per "
            "docs/BACKEND_OPS_CHECKLIST.md."
        )
        raise SystemExit(1 if required else 0)
    for manifest in manifests:
        # Q2-1: a missing manifest or signing failure must fail the
        # publish, never leave a stale .sig beside a new manifest.
        if not manifest.is_file():
            print(f"::error::manifest to sign does not exist: {manifest}")
            raise SystemExit(1)
        print(f"signed {manifest} -> {sign(manifest, private)}")
