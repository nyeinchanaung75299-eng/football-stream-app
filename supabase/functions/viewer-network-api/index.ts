import {createViewerNetworkApi} from '../_shared/viewer_network_api.mjs';
// B3-26: no hardcoded publishable-key fallback. Set VIEWER_PUBLIC_API_KEY
// in Edge secrets BEFORE deploying this version.
const publicKey = Deno.env.get('VIEWER_PUBLIC_API_KEY')?.trim() || '';
Deno.serve(createViewerNetworkApi({apiKey: publicKey}));
