import assert from "node:assert/strict";
import test from "node:test";
import { verifyFeedSyncOidc } from "../supabase/functions/_shared/github_oidc.mjs";

const b64url = (bytes) => Buffer.from(bytes).toString("base64url");
const encode = (obj) => b64url(new TextEncoder().encode(JSON.stringify(obj)));

async function fixture(claimOverrides = {}) {
  const pair = await crypto.subtle.generateKey(
    { name: "RSASSA-PKCS1-v1_5", modulusLength: 2048,
      publicExponent: new Uint8Array([1, 0, 1]), hash: "SHA-256" },
    true, ["sign", "verify"]);
  const now = Date.now();
  const claims = {
    iss: "https://token.actions.githubusercontent.com",
    aud: "nca-feed-sync",
    exp: Math.floor(now / 1000) + 600,
    repository: "nyeinchanaung75299-eng/football-stream-app",
    ref: "refs/heads/main",
    workflow_ref: "nyeinchanaung75299-eng/football-stream-app/.github/workflows/sync-public-feed.yml@refs/heads/main",
    ...claimOverrides,
  };
  const unsigned = encode({ alg: "RS256", kid: "test-kid", typ: "JWT" }) +
    "." + encode(claims);
  const signature = await crypto.subtle.sign(
    "RSASSA-PKCS1-v1_5", pair.privateKey, new TextEncoder().encode(unsigned));
  return {
    token: unsigned + "." + b64url(new Uint8Array(signature)),
    keys: new Map([["test-kid", pair.publicKey]]),
    now,
  };
}

test("accepts the sync workflow OIDC token", async () => {
  const f = await fixture();
  assert.equal(await verifyFeedSyncOidc(f.token, f), true);
});

test("rejects wrong audience, repo, workflow and expiry", async () => {
  for (const overrides of [
    { aud: "other" },
    { repository: "someone/else" },
    { workflow_ref: "nyeinchanaung75299-eng/football-stream-app/.github/workflows/other.yml@refs/heads/main" },
    { exp: 1 },
    { ref: "refs/heads/feature" },
  ]) {
    const f = await fixture(overrides);
    assert.equal(await verifyFeedSyncOidc(f.token, f), false, JSON.stringify(overrides));
  }
});

test("rejects tampered tokens", async () => {
  const f = await fixture();
  const tampered = f.token.slice(0, -4) + "AAAA";
  assert.equal(await verifyFeedSyncOidc(tampered, f), false);
  assert.equal(await verifyFeedSyncOidc("not-a-jwt", f), false);
  assert.equal(await verifyFeedSyncOidc(null, f), false);
});
