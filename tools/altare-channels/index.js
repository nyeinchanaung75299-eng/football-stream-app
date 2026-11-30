const CHANNELS_URL = 'https://woggzixprvyjnfjzsglz.supabase.co/rest/v1/channels';
const CHANNEL_FIELDS = 'id,name,category,image_url,sort_order,epg_id,epg_source';
const CACHE_KEY = 'nca-channels-v2';
const CACHE_SECONDS = 300;
const PAGE_SIZE = 500;

let localEntry;
let pendingRefresh;

const publicHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Expose-Headers': 'X-NCA-Cache',
};

function errorResponse(error, status) {
  return Response.json({ ok: false, error }, {
    status,
    headers: { ...publicHeaders, 'Cache-Control': 'no-store' },
  });
}

function catalogueResponse(entry, cacheState) {
  const maxAge = Math.max(0, Math.min(30, Math.floor((entry.until - Date.now()) / 1000)));
  return new Response(entry.catalogue, {
    headers: {
      ...publicHeaders,
      'Content-Type': 'application/json; charset=utf-8',
      'Cache-Control': `public, max-age=${maxAge}`,
      'X-NCA-Cache': cacheState,
    },
  });
}

async function refreshCatalogue(env) {
  const url = new URL(CHANNELS_URL);
  url.searchParams.set('select', CHANNEL_FIELDS);
  url.searchParams.set('is_active', 'eq.true');
  url.searchParams.set('order', 'category.asc,sort_order.asc,name.asc,id.asc');
  url.searchParams.set('limit', String(PAGE_SIZE));

  const headers = { Accept: 'application/json', apikey: env.NCA_PUBLISHABLE_KEY };
  const signal = AbortSignal.timeout(8000);
  const channels = [];
  for (let offset = 0; offset < 10000; offset += PAGE_SIZE) {
    url.searchParams.set('offset', String(offset));
    const response = await fetch(url.href, { headers, signal });
    if (!response.ok) {
      throw Object.assign(new Error('Supabase channel catalogue unavailable.'), {
        upstreamStatus: response.status,
      });
    }
    const rows = await response.json();
    if (!Array.isArray(rows)) throw new Error('Invalid channel catalogue.');

    for (const row of rows) {
      channels.push({
        id: row.id,
        name: row.name,
        category: row.category,
        image_url: row.image_url,
        sort_order: row.sort_order,
        epg_id: row.epg_id,
        epg_source: row.epg_source,
      });
    }
    if (rows.length < PAGE_SIZE) {
      const entry = {
        catalogue: JSON.stringify({ ok: true, channels }),
        until: Date.now() + CACHE_SECONDS * 1000,
      };
      localEntry = entry;
      try {
        await env.CACHE?.put(CACHE_KEY, JSON.stringify(entry), { expirationTtl: CACHE_SECONDS });
      } catch {
        // The catalogue still works while the shared KV store is unavailable.
      }
      return entry;
    }
  }
  throw new Error('Channel catalogue exceeds page budget.');
}

export default {
  async fetch(request, env) {
    if (new URL(request.url).pathname !== '/channels') {
      return errorResponse('Use /channels to read the catalogue.', 404);
    }
    if (request.method !== 'GET') {
      return errorResponse('Use GET to read the catalogue.', 405);
    }
    if (!env.NCA_PUBLISHABLE_KEY) {
      return errorResponse('Channel catalogue is not configured.', 503);
    }
    if (localEntry?.until > Date.now()) {
      return catalogueResponse(localEntry, 'HIT');
    }
    try {
      const shared = await env.CACHE?.get(CACHE_KEY, 'json');
      if (shared?.until > Date.now() && typeof shared.catalogue === 'string') {
        localEntry = shared;
        return catalogueResponse(shared, 'HIT');
      }
    } catch {
      // Keep serving the public catalogue if KV cannot be read.
    }
    try {
      pendingRefresh ??= refreshCatalogue(env).finally(() => { pendingRefresh = undefined; });
      return catalogueResponse(await pendingRefresh, 'MISS');
    } catch (error) {
      return errorResponse(
        Number.isInteger(error.upstreamStatus)
          ? `Channel catalogue origin returned HTTP ${error.upstreamStatus}.`
          : 'Channel catalogue unavailable.',
        502,
      );
    }
  },
};
