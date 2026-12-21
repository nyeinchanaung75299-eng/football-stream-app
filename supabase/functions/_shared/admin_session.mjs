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
// Test isolation (same pattern as _resetRateLimits): a cached success
// must not leak into a later scenario reusing the same token/base.
export function _resetAdminVerifyCache() { adminVerifyCache.clear(); }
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
  }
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
    return { ok: false, actorId: null, status: 401, reason: "invalid_session" };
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
    if (result.ok && cacheKey && adminVerifyCache.size < 256) {
      adminVerifyCache.set(cacheKey, { until: Date.now() + 20000, result });
    }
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
    if (cacheKey && adminVerifyCache.size < 256) {
      adminVerifyCache.set(cacheKey, { until: Date.now() + 20000, result });
    }
    return result;
  }
  if (value === "invalid_session") {
    return { ok: false, actorId: null, status: 401, reason: "invalid_session" };
  }
  return { ok: false, actorId: null, status: 403, reason: "forbidden" };
}

// Re-exported so handlers importing this module get the strict reader too.
export { readLimitedJson };
