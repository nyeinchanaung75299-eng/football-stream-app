const ISSUER = "https://securetoken.google.com/nca-admin";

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

