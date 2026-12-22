// GitHub Actions OIDC verification for the scheduled feed publisher.
// This removes the need for a shared FEED_SYNC_SECRET pairing: the sync
// workflow proves it is this repo's sync-public-feed workflow on main by
// presenting a short-lived GitHub-signed JWT (audience nca-feed-sync).
const ISSUER = "https://token.actions.githubusercontent.com";
const JWKS_URL = ISSUER + "/.well-known/jwks";
export const FEED_OIDC_AUDIENCE = "nca-feed-sync";
const REPOSITORY = "nyeinchanaung75299-eng/football-stream-app";
const WORKFLOW_PATH = "/.github/workflows/sync-public-feed.yml@refs/heads/main";

let jwksCache = null; // { at, keys: Map<kid, CryptoKey> }
let jwksRefreshAt = 0; // B2-15 unknown-kid refresh cooldown

function b64urlToBytes(value) {
  const padded = value.replace(/-/g, "+").replace(/_/g, "/") +
    "=".repeat((4 - (value.length % 4)) % 4);
  const binary = atob(padded);
  return Uint8Array.from(binary, (c) => c.charCodeAt(0));
}

function decodeJsonSegment(segment) {
  return JSON.parse(new TextDecoder().decode(b64urlToBytes(segment)));
}

async function loadKeys(fetchImpl, now, force = false) {
  if (!force && jwksCache && now - jwksCache.at < 3600000) return jwksCache.keys;
  const response = await fetchImpl(JWKS_URL, {
    headers: { Accept: "application/json" },
    signal: AbortSignal.timeout(8000),
  });
  if (!response.ok) throw new Error("jwks fetch failed");
  const body = await response.json();
  const keys = new Map();
  for (const jwk of body.keys ?? []) {
    if (!jwk.kid || jwk.kty !== "RSA") continue;
    try {
      keys.set(jwk.kid, await crypto.subtle.importKey(
        "jwk", jwk,
        { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
        false, ["verify"],
      ));
    } catch { /* skip unusable key */ }
  }
  if (keys.size === 0) throw new Error("jwks empty");
  jwksCache = { at: now, keys };
  return keys;
}

export async function verifyFeedSyncOidc(token, options = {}) {
  try {
    if (!token || typeof token !== "string" || token.length > 8192) return false;
    const parts = token.split(".");
    if (parts.length !== 3) return false;
    const header = decodeJsonSegment(parts[0]);
    const claims = decodeJsonSegment(parts[1]);
    if (header.alg !== "RS256" || !header.kid) return false;
    const nowSeconds = Math.floor((options.now ?? Date.now()) / 1000);
    if (claims.iss !== ISSUER) return false;
    const audiences = Array.isArray(claims.aud) ? claims.aud : [claims.aud];
    if (!audiences.includes(FEED_OIDC_AUDIENCE)) return false;
    if (typeof claims.exp !== "number" || claims.exp <= nowSeconds) return false;
    // B2-15: iat must be sane (not future, not older than 1h).
    if (claims.iat !== undefined &&
        (typeof claims.iat !== "number" || claims.iat > nowSeconds + 60 ||
         claims.iat < nowSeconds - 3600)) return false;
    if (typeof claims.nbf === "number" && claims.nbf > nowSeconds + 60) return false;
    if (claims.repository !== REPOSITORY) return false;
    if (claims.ref !== "refs/heads/main") return false;
    if (typeof claims.workflow_ref !== "string" ||
        !claims.workflow_ref.endsWith(WORKFLOW_PATH) ||
        !claims.workflow_ref.startsWith(REPOSITORY + "/")) return false;
    let keys = options.keys ??
      await loadKeys(options.fetchImpl ?? fetch, options.now ?? Date.now());
    let key = keys.get(header.kid);
    if (!key && !options.keys) {
      // B2-15: unknown kid may be a GitHub key rotation; refresh JWKS
      // once per 5-minute cooldown instead of failing for an hour.
      const nowMs = options.now ?? Date.now();
      if (nowMs - jwksRefreshAt > 300000) {
        jwksRefreshAt = nowMs;
        keys = await loadKeys(options.fetchImpl ?? fetch, nowMs, true);
        key = keys.get(header.kid);
      }
    }
    if (!key) return false;
    return await crypto.subtle.verify(
      "RSASSA-PKCS1-v1_5", key,
      b64urlToBytes(parts[2]),
      new TextEncoder().encode(parts[0] + "." + parts[1]),
    );
  } catch {
    return false;
  }
}
