#!/usr/bin/env python3
"""Set the Firebase Admin gate claim for a UID already linked to an NCA Admin."""
import argparse
import json
import subprocess
import urllib.error
import urllib.request

PROJECT_ID = "nca-admin"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("uid", help="Firebase UID of the existing NCA Admin")
    args = parser.parse_args()
    token = subprocess.check_output(
        ["gcloud", "auth", "print-access-token"], text=True
    ).strip()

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
            return json.load(response)

    try:
        users = request("lookup", {"localId": [args.uid]}).get("users", [])
        if len(users) != 1 or users[0].get("localId") != args.uid:
            raise SystemExit("Firebase user not found in nca-admin.")
        claims = json.loads(users[0].get("customAttributes") or "{}")
        if claims.get("role") != "authenticated":
            raise SystemExit("The existing Supabase authenticated claim is required.")
        if claims.get("nca_admin") is not True:
            claims["nca_admin"] = True
            request("update", {
                "localId": args.uid,
                "customAttributes": json.dumps(claims, separators=(",", ":")),
            })
            updated = request("lookup", {"localId": [args.uid]}).get("users", [])
            saved = json.loads(updated[0].get("customAttributes") or "{}") if updated else {}
            if saved.get("nca_admin") is not True:
                raise SystemExit("Firebase did not confirm the Admin claim.")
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
    print("Firebase Admin claim is set.")


if __name__ == "__main__":
    main()
