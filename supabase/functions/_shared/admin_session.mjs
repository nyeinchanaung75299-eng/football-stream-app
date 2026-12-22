// One shared live-session admin check for every Edge Function (B2-05).
// RLS already delegates to check_source_match_admin_session(), which
// verifies the live auth.sessions row, ban/deletion/anonymous state and
// the admin role together. Role-only profile lookups elsewhere diverged
// from that semantics, so functions must use this helper instead.
// Firebase-issued admin tokens keep their existing route:
// nca_admin_profile_id() verifies issuer/signature in PostgREST and
// returns the profile id only for admins.
import { usesFirebaseAdminIdentity } from "./admin_firebase_identity.mjs";
import { readLimitedJson, readLimitedText } from "./limited_body.mjs";

const PROFILE_ID = /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;

/**
 * @returns {Promise<{ok:boolean, actorId:string|null, status:number, reason:string}>}
 * status is the HTTP status a handler should return when ok is false:
 * 401 invalid/missing session, 403 signed-in non-admin, 503 check failed.
 */
const adminVerifyCache = new Map(); // token-hash -> {until,result} B3-47
const adminVerifyInflight = new Map(); // B2-16 single-flight per token hash
// Test isolation (same pattern as _resetRateLimits): a cached success
// must not leak into a later scenario reusing the same token/base.
export function _resetAdminVerifyCache() {
  adminVerifyCache.clear(); adminVerifyInflight.clear();
}
function cacheAdminResult(cacheKey, result) {
  if (!cacheKey) return;
  // B-29: sweep expired entries so a full cache recovers; B2-16:
  // negative results cached briefly (8s) so invalid-token floods do
  // not each cost an RPC. 503 (check unavailable) is never cached.
  if (adminVerifyCache.size >= 256) {
    for (const [k, v] of adminVerifyCache)
      if (v.until <= Date.now()) adminVerifyCache.delete(k);
    while (adminVerifyCache.size >= 256)
      adminVerifyCache.delete(adminVerifyCache.keys().next().value);
  }
  // 403 (valid session, role may be granted) and 503 are not cached;
  // only success and 401 (invalid-token floods) are.
  if (result.status === 503 || result.status === 403) return;
  adminVerifyCache.set(cacheKey, { until: Date.now() + 8000, result });
}
export async function verifyAdminSession({ authorization, base, key, fetcher = fetch } = {}) {
  const auth = String(authorization || "");
  let cacheKey = null;
  if (/^Bearer \S+$/.test(auth) && auth.length <= 12000 && base && key) {
    // Key is part of the identity: a result verified under one API key
    // must not answer for another.
    const digest = await crypto.subtle.digest(
      "SHA-256", new TextEncoder().encode(auth + "|" + base + "|" + key));
    cacheKey = Array.from(new Uint8Array(digest), b => b.toString(16).padStart(2, "0")).join("");
    const hit = adminVerifyCache.get(cacheKey);
    if (hit && hit.until > Date.now()) return hit.result;
    if (hit) adminVerifyCache.delete(cacheKey);
    const pending = adminVerifyInflight.get(cacheKey);
    if (pending) return pending;
  }
  const work = verifyAdminSessionOnce({ authorization, base, key, fetcher, cacheKey });
  if (cacheKey) {
    adminVerifyInflight.set(cacheKey, work);
    work.finally(() => {
      if (adminVerifyInflight.get(cacheKey) === work)
        adminVerifyInflight.delete(cacheKey);
    }).catch(() => {});
  }
  return work;
}
async function verifyAdminSessionOnce({ authorization, base, key, fetcher, cacheKey }) {
  const auth = String(authorization || "");
  if (!/^Bearer \S+$/.test(auth) || auth.length > 12000 || !base || !key) {
    return { ok: false, actorId: null, status: 401, reason: "missing_session" };
  }
  const firebase = usesFirebaseAdminIdentity(auth);
  const rpc = firebase ? "nca_admin_profile_id" : "check_source_match_admin_session";
  let response;
  try {
    response = await fetcher(String(base).replace(/\/+$/, "") + "/rest/v1/rpc/" + rpc, {
      method: "POST",
      redirect: "manual",
      headers: { apikey: key, Authorization: auth, "Content-Type": "application/json", Accept: "application/json" },
      body: "{}",
      signal: AbortSignal.timeout(7000),
    });
  } catch {
    return { ok: false, actorId: null, status: 503, reason: "check_unavailable" };
  }
  if (response.status === 401) {
    await response.body?.cancel?.().catch(() => {});
    const result = { ok: false, actorId: null, status: 401, reason: "invalid_session" };
    cacheAdminResult(cacheKey, result);
    return result;
  }
  if (!response.ok) {
    await response.body?.cancel?.().catch(() => {});
    return { ok: false, actorId: null, status: 503, reason: "check_unavailable" };
  }
  // RPC returns a bare JSON string ("admin"/uuid); read it bounded.
  let value = null;
  try {
    const text = await readLimitedText(response, { limit: 4096 });
    value = JSON.parse(text);
  } catch { value = null; }
  if (firebase) {
    const result = typeof value === "string" && PROFILE_ID.test(value)
      ? { ok: true, actorId: value, status: 200, reason: "admin" }
      : { ok: false, actorId: null, status: 403, reason: "forbidden" };
    cacheAdminResult(cacheKey, result); // B-29 8s TTL, revocation window shrinks
    return result;
  }
  if (value === "admin") {
    // The RPC has verified this session+role, so the JWT subject is now a
    // trustworthy per-admin identity for rate-limit buckets.
    let actorId = null;
    try {
      let payload = auth.slice(7).split(".")[1].replace(/-/g, "+").replace(/_/g, "/");
      payload += "=".repeat((4 - payload.length % 4) % 4); // B3-47 base64url padding
      const claims = JSON.parse(new TextDecoder().decode(
        Uint8Array.from(atob(payload), c => c.charCodeAt(0))));
      if (typeof claims?.sub === "string" && PROFILE_ID.test(claims.sub)) actorId = claims.sub;
    } catch { actorId = null; }
    const result = { ok: true, actorId, status: 200, reason: "admin" };
    cacheAdminResult(cacheKey, result);
    return result;
  }
  if (value === "invalid_session") {
    const result = { ok: false, actorId: null, status: 401, reason: "invalid_session" };
    cacheAdminResult(cacheKey, result);
    return result;
  }
  const result = { ok: false, actorId: null, status: 403, reason: "forbidden" };
  cacheAdminResult(cacheKey, result);
  return result;
}

// Re-exported so handlers importing this module get the strict reader too.
export { readLimitedJson };
