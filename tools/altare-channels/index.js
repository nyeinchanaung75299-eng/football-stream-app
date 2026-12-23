const CHANNELS_URL = 'https://woggzixprvyjnfjzsglz.supabase.co/rest/v1/channels';
const CHANNEL_FIELDS = 'id,name,category,image_url,sort_order,epg_id,epg_source';
// W-43: no Workers KV at all (was up to ~288 writes/day = 29% of the
// free quota). Freshness comes from in-isolate memory + the Cache API +
// CDN s-maxage/stale-while-revalidate; stale is served on origin failure.
const CACHE_SECONDS = 300;
const STALE_SECONDS = 86400;
const PAGE_SIZE = 500;

let localEntry;
let pendingRefresh;

const publicHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Methods': 'GET, HEAD, OPTIONS',
  'Access-Control-Max-Age': '86400',
  'Access-Control-Expose-Headers': 'X-NCA-Cache',
};

function errorResponse(error, status) {
  return Response.json({ ok: false, error }, {
    status,
    headers: { ...publicHeaders, 'Cache-Control': 'no-store' },
  });
}

function catalogueResponse(entry, cacheState, headOnly = false) {
  const freshFor = Math.max(0, Math.floor((entry.until - Date.now()) / 1000));
  return new Response(headOnly ? null : entry.catalogue, {
    headers: {
      ...publicHeaders,
      'Content-Type': 'application/json; charset=utf-8',
      'Cache-Control': `public, max-age=${Math.min(60, freshFor)}, s-maxage=300, ` +
        'stale-while-revalidate=600, stale-if-error=86400',
      'X-NCA-Cache': cacheState,
    },
  });
}

function cacheRequest(request) {
  const url = new URL(request.url);
  url.search = '';
  return new Request(url.toString(), { method: 'GET' });
}
async function readSharedCache(request) {
  try {
    const hit = await caches.default.match(cacheRequest(request));
    if (!hit) return null;
    const entry = await hit.json();
    return typeof entry?.catalogue === 'string' ? entry : null;
  } catch { return null; }
}
function writeSharedCache(request, entry, ctx) {
  try {
    const stored = new Response(JSON.stringify(entry), {
      headers: { 'Content-Type': 'application/json',
        'Cache-Control': `public, max-age=${STALE_SECONDS}` },
    });
    const put = caches.default.put(cacheRequest(request), stored);
    if (ctx?.waitUntil) ctx.waitUntil(put); else put.catch(() => {});
  } catch { /* Cache API unavailable: memory + CDN headers still apply. */ }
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
      return entry;
    }
  }
  throw new Error('Channel catalogue exceeds page budget.');
}

export default {
  async fetch(request, env, ctx) {
    // Q-1: deployed-SHA health for drift-check (--var BUILD_SHA).
    if (new URL(request.url).pathname === '/health') {
      return Response.json({ ok: true, service: 'nca-altare-channels',
        sha: env.BUILD_SHA || null, now: new Date().toISOString() },
        { headers: publicHeaders });
    }
    if (new URL(request.url).pathname !== '/channels') {
      return errorResponse('Use /channels to read the catalogue.', 404);
    }
    if (request.method === 'OPTIONS') {
      return new Response(null, { status: 204, headers: publicHeaders });
    }
    if (!['GET', 'HEAD'].includes(request.method)) {
      return errorResponse('Use GET to read the catalogue.', 405);
    }
    const headOnly = request.method === 'HEAD';
    if (!env.NCA_PUBLISHABLE_KEY) {
      return errorResponse('Channel catalogue is not configured.', 503);
    }
    if (localEntry?.until > Date.now()) {
      return catalogueResponse(localEntry, 'HIT', headOnly);
    }
    const shared = await readSharedCache(request);
    if (shared?.until > Date.now()) {
      localEntry = shared;
      return catalogueResponse(shared, 'HIT', headOnly);
    }
    const stale = localEntry || shared;
    try {
      pendingRefresh ??= refreshCatalogue(env).finally(() => { pendingRefresh = undefined; });
      const entry = await pendingRefresh;
      writeSharedCache(request, entry, ctx);
      return catalogueResponse(entry, 'MISS', headOnly);
    } catch (error) {
      // Serve stale (up to a day old) rather than failing the catalogue.
      if (stale && Date.now() - stale.until < STALE_SECONDS * 1000) {
        return catalogueResponse(stale, 'STALE', headOnly);
      }
      return errorResponse(
        Number.isInteger(error.upstreamStatus)
          ? `Channel catalogue origin returned HTTP ${error.upstreamStatus}.`
          : 'Channel catalogue unavailable.',
        502,
      );
    }
  },
};
