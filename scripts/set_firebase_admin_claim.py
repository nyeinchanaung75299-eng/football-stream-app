#!/usr/bin/env python3
"""Set or revoke the Firebase Admin gate claim for a linked NCA Admin UID.

The Identity Toolkit update API has no compare-and-set precondition, so
this narrows the lookup/update race (B2-39) by re-reading the user
immediately before writing, merging into the freshest claims, and
verifying afterwards that every pre-existing claim survived. If another
writer changed claims in between, the run fails loudly instead of
silently overwriting them. Use --revoke to deprovision cleanly.
"""
import argparse
import json
import re
import subprocess
import urllib.error
import urllib.request

PROJECT_ID = "nca-admin"
MAX_RESPONSE_BYTES = 256 * 1024
UID_PATTERN = re.compile(r"^[A-Za-z0-9_-]{1,128}$")


def access_token():
    return subprocess.check_output(
        ["gcloud", "auth", "print-access-token"], text=True
    ).strip()


def make_request(token):
    def request(action, payload):
        req = urllib.request.Request(
            f"https://identitytoolkit.googleapis.com/v1/projects/{PROJECT_ID}/accounts:{action}",
            data=json.dumps(payload).encode(),
            headers={
                "Authorization": f"Bearer {token}",
                "Content-Type": "application/json",
                "X-Goog-User-Project": PROJECT_ID,
            },
        )
        with urllib.request.urlopen(req, timeout=15) as response:
            raw = response.read(MAX_RESPONSE_BYTES + 1)
        if len(raw) > MAX_RESPONSE_BYTES:
            raise SystemExit("Firebase response exceeded the size limit.")
        return json.loads(raw.decode("utf-8"))

    return request


def lookup_claims(request, uid):
    users = request("lookup", {"localId": [uid]}).get("users", [])
    if len(users) != 1 or users[0].get("localId") != uid:
        raise SystemExit("Firebase user not found in nca-admin.")
    claims = json.loads(users[0].get("customAttributes") or "{}")
    if not isinstance(claims, dict):
        raise SystemExit("Firebase custom claims are not an object; refusing to overwrite.")
    return claims


def set_admin_claim(request, uid, revoke=False):
    claims = lookup_claims(request, uid)
    if not revoke and claims.get("role") != "authenticated":
        raise SystemExit("The existing Supabase authenticated claim is required.")
    if (not revoke and claims.get("nca_admin") is True) or \
            (revoke and "nca_admin" not in claims):
        return False
    # Re-read immediately before the write and merge into the freshest
    # claims; abort if a concurrent writer changed anything since the
    # first lookup, rather than clobbering their update.
    fresh = lookup_claims(request, uid)
    if fresh != claims:
        raise SystemExit(
            "Firebase claims changed concurrently; re-run to apply on top of the new state."
        )
    if not revoke and fresh.get("role") != "authenticated":
        raise SystemExit("The existing Supabase authenticated claim is required.")
    updated = dict(fresh)
    if revoke:
        updated.pop("nca_admin", None)
    else:
        updated["nca_admin"] = True
    request("update", {
        "localId": uid,
        "customAttributes": json.dumps(updated, separators=(",", ":")),
    })
    saved = lookup_claims(request, uid)
    if saved != updated:
        raise SystemExit(
            "Firebase did not confirm the exact claim set; check for a concurrent writer."
        )
    return True


def main(argv=None, request=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("uid", help="Firebase UID of the existing NCA Admin")
    parser.add_argument(
        "--revoke", action="store_true",
        help="remove the nca_admin claim instead of setting it",
    )
    args = parser.parse_args(argv)
    if not UID_PATTERN.fullmatch(args.uid):
        raise SystemExit("Invalid Firebase UID.")
    if request is None:
        request = make_request(access_token())
    try:
        changed = set_admin_claim(request, args.uid, revoke=args.revoke)
    except urllib.error.HTTPError as error:
        try:
            details = json.load(error).get("error", {})
        except (ValueError, OSError):
            details = {}
        reasons = [item["reason"] for item in details.get("details", [])
                   if isinstance(item, dict) and "reason" in item]
        message = details.get("message", "No error detail provided.")
        reason = ", ".join(reasons)
        raise SystemExit(
            f"Firebase rejected the request (HTTP {error.code}): {message}"
            + (f" [{reason}]" if reason else "")
        ) from None
    if args.revoke:
        print("Firebase Admin claim is revoked." if changed
              else "Firebase Admin claim was already absent.")
    else:
        print("Firebase Admin claim is set.")


if __name__ == "__main__":
    main()
