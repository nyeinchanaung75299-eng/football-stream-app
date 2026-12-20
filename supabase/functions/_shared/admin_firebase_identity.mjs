import { readLimitedText } from "./limited_body.mjs";
const ISSUER = "https://securetoken.google.com/nca-admin";
const PROFILE_ID = /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;

// Decoding here only selects a verification route. PostgREST verifies the
// signature, issuer and expiry before the protected profile RPC runs.
export function usesFirebaseAdminIdentity(authorization) {
  const payload = /^Bearer [\w-]+\.([\w-]+)\.[\w-]+$/i.exec(authorization || "")?.[1];
  if (!payload || payload.length > 8192) return false;
  try {
    const base64 = payload.replace(/-/g, "+").replace(/_/g, "/");
    const bytes = Uint8Array.from(atob(base64), char => char.charCodeAt(0));
    return JSON.parse(new TextDecoder().decode(bytes))?.iss === ISSUER;
  } catch {
    return false;
  }
}

export async function getCompatibleAdminUser(client, authorization) {
  if (!usesFirebaseAdminIdentity(authorization)) return client.auth.getUser();
  const { data, error } = await client.rpc("nca_admin_profile_id")
    .abortSignal(AbortSignal.timeout(7000));
  return { data: { user: typeof data === "string" && PROFILE_ID.test(data) ? { id: data } : null }, error };
}

export async function lookupFirebaseAdmin(authorization, base, key, fetcher = fetch) {
  if (!usesFirebaseAdminIdentity(authorization) || !base || !key) return null;
  const response = await fetcher(base.replace(/\/+$/, "") + "/rest/v1/rpc/nca_admin_profile_id", {
    method: "POST",
    redirect: "error",
    headers: { apikey: key, Authorization: authorization, "Content-Type": "application/json" },
    body: "{}",
    signal: AbortSignal.timeout(7000),
  });
  if (!response.ok) { await response.body?.cancel?.().catch(() => {}); return null; }
  let id = null;
  try { id = JSON.parse(await readLimitedText(response, { limit: 4096 })); } catch { return null; }
  return typeof id === "string" && PROFILE_ID.test(id) ? id : null;
}
