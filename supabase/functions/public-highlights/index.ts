import {publicHighlightsRequest} from '../_shared/public_highlights.mjs';
import {createClient} from "jsr:@supabase/supabase-js@2";

// B3-25: raw highlight lines are returned only when the caller proves
// the gateway secret (the Cloudflare Worker, which re-wraps them in
// protected /p/ sessions). Verification is a service-role RPC against
// the hashed gateway secrets, so no new shared secret is needed and a
// direct anonymous call always gets stripped metadata-only lines.
Deno.serve(async (request: Request) => {
  let trusted = false;
  const gateway = request.headers.get('x-nca-playback-gateway') || '';
  const url = Deno.env.get('SUPABASE_URL');
  const serviceRole = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
  if (gateway && url && serviceRole) {
    try {
      const admin = createClient(url, serviceRole);
      const {data, error} = await admin.rpc('verify_gateway_secret',
        {p_secret: gateway, p_scope: 'read'});
      trusted = !error && data === true;
    } catch { trusted = false; }
  }
  return publicHighlightsRequest(request, {trusted});
});
