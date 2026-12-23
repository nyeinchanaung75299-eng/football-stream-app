import {publicHighlightsRequest} from '../_shared/public_highlights.mjs';
import {allowRate, clientIp} from '../_shared/rate_limit.mjs';
import {createClient} from "jsr:@supabase/supabase-js@2.49.1";

// B3-25: raw highlight lines are returned only when the caller proves
// the gateway secret (the Cloudflare Worker, which re-wraps them in
// protected /p/ sessions). Verification is a service-role RPC against
// the hashed gateway secrets, so no new shared secret is needed and a
// direct anonymous call always gets stripped metadata-only lines.
// B-5: fingerprint cache + rejected cache + per-IP limit so gateway
// guessing is not one service-role RPC per request.
let verifiedGateway: {fingerprint: string; until: number} | null = null;
const rejectedGateways = new Map<string, number>();
const gatewayChecks = new Map<string, Promise<boolean>>();
async function gatewayTrusted(request: Request): Promise<boolean> {
  const gateway = request.headers.get('x-nca-playback-gateway') || '';
  const url = Deno.env.get('SUPABASE_URL');
  const serviceRole = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
  if (!gateway || gateway.length > 512 || !url || !serviceRole) return false;
  const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(gateway));
  const fingerprint = Array.from(new Uint8Array(digest),
    (b) => b.toString(16).padStart(2, '0')).join('');
  if (verifiedGateway?.fingerprint === fingerprint && verifiedGateway.until > Date.now())
    return true;
  if ((rejectedGateways.get(fingerprint) || 0) > Date.now()) return false;
  if (!allowRate('public-highlights-gateway', clientIp(request), 10)) return false;
  let pending = gatewayChecks.get(fingerprint);
  if (!pending) {
    pending = (async () => {
      try {
        const admin = createClient(url, serviceRole);
        const {data, error} = await admin.rpc('verify_gateway_secret',
          {p_secret: gateway});
        const ok = !error && data === true;
        if (ok) verifiedGateway = {fingerprint, until: Date.now() + 60000};
        else {
          if (rejectedGateways.size > 1024) rejectedGateways.clear();
          rejectedGateways.set(fingerprint, Date.now() + 30000);
        }
        return ok;
      } catch { return false; }
    })().finally(() => gatewayChecks.delete(fingerprint));
    gatewayChecks.set(fingerprint, pending);
  }
  return pending;
}
Deno.serve(async (request: Request) => {
  return publicHighlightsRequest(request, {trusted: await gatewayTrusted(request)});
});
