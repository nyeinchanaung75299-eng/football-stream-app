const DEFAULT_MIRROR =
  "https://raw.githubusercontent.com/" +
  "nyeinchanaung75299-eng/football-stream-app/" +
  "feed/public/matches.json";

const MATCH_FIELDS = [
  "id", "league", "home_team", "away_team", "home_logo_url",
  "away_logo_url", "kickoff_at", "is_live", "sort_order",
  "status_short", "is_finished", "source", "is_featured", "publish_state", "updated_at",
];

const SOFT_RATE_LIMITS = new Map();
const WS_CONNECTIONS = new Map();
const INVALID_TOKEN_COUNTS = new Map();
const PLAYBACK_SESSION_AAD = new TextEncoder().encode(
  "nca-playback-session-v1",
);
const METADATA_TIMEOUT_MS = 8000;
const MEDIA_HEADER_TIMEOUT_MS = 10000;
const MANIFEST_BODY_TIMEOUT_MS = 10000;
const MAX_METADATA_BYTES = 2 * 1024 * 1024;
const MAX_ADMIN_REQUEST_BYTES = 512 * 1024;
const ADMIN_UPSTREAM_TIMEOUT_MS = 55000;
const VIEWER_LOOKUPS = new Map(); // B3-55 module-level, not env-keyed
// This guide only supplies public programme metadata. It is deliberately kept
// separate from stream discovery and playback: no stream URL, token or DRM
// field is accepted or returned by the route below.
const TV_GUIDE_ORIGIN = "https://my-channels-match-guide.vercel.app";
const TV_GUIDE_MAX_DAYS = 8;

// Alias failover can reach the same Worker several times while a provider is
// still answering. Share only work already in progress, scoped to this env.
// Never retain completed results: removals and successful empty lists stay fresh.
function coalesceViewerLookup(env, key, load) {
  const pending = VIEWER_LOOKUPS;
  const existing = pending.get(key);
  if (existing) return existing;
  if (pending.size >= 128) return load();
  const request = Promise.resolve().then(load).finally(() => {
    if (pending.get(key) === request) pending.delete(key);
  });
  pending.set(key, request);
  return request;
}

// B3-08: short completed-result cache (bounded, shed-new, no KV).
const COMPLETED_CACHE = new Map();
function completedCacheGet(key) {
  const hit = COMPLETED_CACHE.get(key);
  if (!hit) return null;
  if (hit.until <= Date.now()) { COMPLETED_CACHE.delete(key); return null; }
  return hit.value;
}
function completedCacheSet(key, value, ttlMs) {
  if (COMPLETED_CACHE.size >= 256 && !COMPLETED_CACHE.has(key)) {
    for (const [k, v] of COMPLETED_CACHE) if (v.until <= Date.now()) COMPLETED_CACHE.delete(k);
    if (COMPLETED_CACHE.size >= 256) return;
  }
  COMPLETED_CACHE.set(key, { value, until: Date.now() + ttlMs });
}

// F#99/F#100: app controls (kill switches + banner) from Supabase RPC,
// cached in-isolate for 60s. Fail-open: a controls outage must never take
// playback down, it only loses the ability to kill a source/banner.
const APP_CONTROLS_FALLBACK = {kill_switches:{},banner:null};
async function loadAppControls(env) {
  const cached = completedCacheGet('app-controls');
  if (cached) return cached;
  return coalesceViewerLookup(env, 'app-controls', () => loadAppControlsOnce(env));
}
async function loadAppControlsOnce(env) {
  const cached = completedCacheGet('app-controls');
  if (cached) return cached;
  let controls = APP_CONTROLS_FALLBACK;
  let loaded = false;
  try {
    const base = env?.SUPABASE_URL?.trim();
    const key = env?.SUPABASE_PUBLISHABLE_KEY?.trim();
    if (base && key) {
      const {data} = await fetchJsonWithTimeout(
        base.replace(/\/$/,'') + '/rest/v1/rpc/get_app_controls',
        {method:'POST',headers:{apikey:key,Accept:'application/json',
          'Content-Type':'application/json'},body:'{}'}, 4000);
      if (data && typeof data === 'object' &&
          data.kill_switches && typeof data.kill_switches === 'object') {
        controls = {kill_switches:data.kill_switches,
          banner:data.banner || null,
          generated_at:data.generated_at || null};
        loaded = true;
      }
    }
  } catch (error) {
    // Fail open with the fallback above, but never silently: a controls
    // outage disables kill switches/banner, so it must be visible.
    console.error(JSON.stringify({event:'app_controls_load_failed',
      category:error?.name || 'Error'}));
  }
  // B-6: failure fallback only 8s so a kill switch is not delayed 60s.
  completedCacheSet('app-controls', controls, loaded ? 60000 : 8000);
  return controls;
}
function sourceDisabledResponse(source, controls) {
  const entry = controls?.kill_switches?.[source] || {};
  return json({ok:false,error:'This source is temporarily unavailable.',
    code:'source_disabled',source,
    reason_my:entry.reason_my || null,reason_en:entry.reason_en || null,
    disabled_until:entry.disabled_until || null},
    503,{'Cache-Control':'no-store','Retry-After':'300'});
}
async function sourceKillSwitch(env, source) {
  const controls = await loadAppControls(env);
  return controls.kill_switches?.[source]?.disabled
    ? sourceDisabledResponse(source, controls) : null;
}

// F#75: broken-line report intake. The client sends ids/category only,
// never a stream URL or key; the reporter identity is stored as a hash
// of client IP + optional installation id, and the DB RPC re-verifies
// the gateway secret so direct PostgREST callers cannot forge reports.
async function handleLineReport(request, env) {
  if (!(await allowRequest(request, env, 'line-report', 10)))
    return json({error:'Too many reports. Please retry shortly.'},429,
      {'Cache-Control':'no-store','Retry-After':'60'});
  const base = env?.SUPABASE_URL?.trim();
  const key = env?.SUPABASE_PUBLISHABLE_KEY?.trim();
  const secret = env?.PLAYBACK_BACKEND_WRITE_SECRET?.trim() ||
    env?.PLAYBACK_BACKEND_SECRET?.trim();
  if (!base || !key || !secret)
    return json({error:'Reports are unavailable.'},503,
      {'Cache-Control':'no-store'});
  let body;
  try { body = JSON.parse(await readBoundedText(request, 4096) || '{}'); }
  catch { return json({error:'Invalid report.'},400,{'Cache-Control':'no-store'}); }
  const category = String(body?.category || '');
  if (!['not_opening','buffering','no_audio','wrong_match','other']
      .includes(category))
    return json({error:'Invalid report category.'},400,
      {'Cache-Control':'no-store'});
  const uuid = (value) => /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i
    .test(String(value || '')) ? String(value).toLowerCase() : null;
  const source = ['live','channels','soco','yyzb','cola','fawa','arena',
    'repository','highlights'].includes(body?.source) ? body.source : null;
  const matchId = uuid(body?.match_id), channelId = uuid(body?.channel_id);
  const lineId = uuid(body?.line_id), streamLinkId = uuid(body?.stream_link_id);
  // Target identity: derived from ids where possible; a client-supplied
  // key is accepted only in a URL-free charset (source-browser line ids).
  let targetKey = streamLinkId ? 'stream:' + streamLinkId
    : lineId ? 'channel-line:' + lineId
    : matchId ? 'match:' + matchId
    : channelId ? 'channel:' + channelId : null;
  if (!targetKey && typeof body?.target_key === 'string' &&
      /^[A-Za-z0-9:_-]{1,200}$/.test(body.target_key))
    targetKey = (source ? source + ':' : '') + body.target_key;
  if (!targetKey)
    return json({error:'Report target is required.'},400,
      {'Cache-Control':'no-store'});
  const installationId = uuid(body?.installation_id) || '';
  const clientIp = await signedRelayClientIp(request, env) ||
    request.headers.get('CF-Connecting-IP') || 'unknown';
  const digest = await crypto.subtle.digest('SHA-256',
    new TextEncoder().encode(
      'line-report-v1:' + clientIp + '|' + installationId));
  const reporterHash = [...new Uint8Array(digest)]
    .map((b) => b.toString(16).padStart(2,'0')).join('');
  try {
    const {data} = await fetchJsonWithTimeout(
      base.replace(/\/$/,'') + '/rest/v1/rpc/submit_line_report',
      {method:'POST',headers:{apikey:key,Accept:'application/json',
        'Content-Type':'application/json'},
       body:JSON.stringify({p_secret:secret,p_reporter_hash:reporterHash,
         p_target_key:targetKey,p_category:category,p_source:source,
         p_match_id:matchId,p_channel_id:channelId,p_line_id:lineId,
         p_stream_link_id:streamLinkId,
         p_app_version:String(body?.app_version || '').slice(0,32) || null,
         p_route:isRelayedRequest(request) ? 'vercel' : 'cloudflare'})},
      8000);
    const outcome = typeof data === 'string' ? data : 'ok';
    if (outcome === 'invalid') // B-41 nonexistent target
      return json({ok:false,error:'Report target not found.'},400,
        {'Cache-Control':'no-store'});
    if (outcome === 'cap' || outcome === 'global_cap')
      return json({ok:false,error:'Too many reports. Please retry later.',
        status:outcome},429,{'Cache-Control':'no-store','Retry-After':'3600'});
    return json({ok:true,status:outcome},200,{'Cache-Control':'no-store'});
  } catch {
    return json({error:'Report could not be saved. Please retry.'},502,
      {'Cache-Control':'no-store'});
  }
}

// B3-25: highlight detail lines arrive raw only on the gateway-verified
// Worker path; re-wrap each in a protected /p/ session (referer/origin
// move inside the encrypted session, UA is dropped) so clients never see
// the upstream URL or headers. Lines that cannot be protected are
// returned metadata-only instead of leaking.
async function protectedHighlightLines(lines, env, publicOrigin, request) {
  const raw = (Array.isArray(lines) ? lines : []).slice(0, 20);
  const candidates = raw.map((line, index) => ({
    id: line?.id || 'highlight-' + index,
    label: line?.label || 'Highlight',
    resolution: line?.resolution || null,
    stream_type: line?.stream_type || 'auto',
    stream_url: line?.stream_url || '',
    referer: line?.referer || '', origin: line?.origin || '',
    key_id: null, key_data: null, use_webview: false, is_active: true,
    priority: index + 1, available_from: null, expires_at: null,
    health_status: line?.health_status || 'unknown',
  }));
  const protectedLines = await protectedClientLinks(
    candidates, env, publicOrigin, request);
  const byId = new Map(protectedLines.map((line) => [String(line.id), line]));
  return raw.map((line, index) => {
    const wrapped = byId.get(String(line?.id || 'highlight-' + index));
    if (!wrapped) return {id:line?.id || null,label:line?.label || null,
      stream_type:line?.stream_type || null,stream_url:null,
      protected_proxy:true,playback_verified:false};
    return {id:wrapped.id,label:wrapped.label,
      stream_type:wrapped.stream_type,stream_url:wrapped.stream_url,
      referer:null,origin:null,protected_proxy:true,
      playback_verified:false,expires_at:wrapped.expires_at};
  });
}

export default {
  async scheduled(_controller,env,ctx) {
    const {refreshSocoSnapshot}=await import('./soco_snapshot.mjs');
    ctx.waitUntil((async()=>{
      // F#99: a killed Soco source must not burn KV puts on cron either.
      const controls=await loadAppControls(env);
      if(controls.kill_switches?.soco?.disabled){
        console.log(JSON.stringify({event:'soco_snapshot_refresh',
          attempted_at:new Date().toISOString(),ok:false,
          reason:'kill_switch',kv_puts:0}));
        return;
      }
      return refreshSocoSnapshot(env);
    })().catch(error=>{
      console.error(JSON.stringify({event:'soco_snapshot_refresh_failed',
        category:error?.name || 'Error'}));
    }).then(async result=>{
      if(!result)return;
      const status={event:'soco_snapshot_refresh',attempted_at:new Date().toISOString(),...result};
      // No KV status write: cron runs every 15 minutes and this put alone
      // was 144 writes/day against the 1k/day free write cap. The log line
      // carries the same status for observability.
      console.log(JSON.stringify(status));
    }));
  },
  async fetch(request, env, ctx) {
    const url = new URL(request.url);

    if (url.hostname.startsWith("supabase-api.") ||
        /^\/(auth|rest|functions|storage|realtime)\/v1(?:\/|$)/.test(url.pathname)) {
      return handleSupabaseRelay(request, env);
    }

    if (url.pathname === '/backend-health') {
      const health = new URL(request.url);
      health.pathname = '/auth/v1/health';
      return handleSupabaseRelay(new Request(health, request), env);
    }

    if (request.method === "OPTIONS") {
      // B3-50: preflight only for known routes.
      const known = /^\/(health|matches|channels|tv-schedule|highlights|backend-health|app-config|reports)$/.test(url.pathname) ||
        /^\/(matches|channels)\/[^/]+\/streams$/.test(url.pathname) ||
        /^\/sources\/(soco|yyzb|fawa|cola|arena|repository)\/(matches|streams)$/.test(url.pathname) ||
        /^\/p\/[A-Za-z0-9_-]+(?:\/.*)?$/.test(url.pathname) ||
        /^\/(team-logos|channel-logos)\//.test(url.pathname) ||
        /^\/admin\//.test(url.pathname);
      if (!known) return json({ error: "Not found." }, 404);
      return new Response(null, { status: 204, headers: corsHeaders() });
    }
    // B3-50/A7: HEAD must not re-run a full GET fill. Health/app-config
    // are answered directly, highlights HEAD never reaches Supabase, and
    // catalogue HEADs lose fresh/no-cache so they can only hit the edge
    // cache (or warm it once) under a dedicated HEAD budget.
    if (request.method === "HEAD" &&
        ["/health", "/matches", "/channels", "/tv-schedule", "/highlights", "/app-config"].includes(url.pathname)) {
      if(!(await allowRequest(request,env,'metadata-head',60)))
        return json({error:'Too many requests'},429,{'Cache-Control':'no-store','Retry-After':'60'});
      if(url.pathname==='/health')
        return new Response(null,{headers:{...corsHeaders(),
          'Content-Type':'application/json','Cache-Control':'no-store'}});
      if(url.pathname==='/highlights')
        return new Response(null,{headers:{...corsHeaders(),
          'Content-Type':'application/json',
          'Cache-Control':'public, max-age=30, s-maxage=60'}});
      // B-33: HEAD never triggers a catalogue fill. Answer from the
      // edge cache when present, otherwise a header-only 200.
      const cache = globalThis.caches?.default;
      const headKeys = {
        '/matches': 'https://football-api.nyeinchanaung.us.ci/_matches-catalog/' +
          new URL(env.SUPABASE_URL || 'https://unconfigured.invalid').hostname,
        '/channels': 'https://football-api.nyeinchanaung.us.ci/_channels-response/' +
          new URL(env.SUPABASE_URL || 'https://unconfigured.invalid').hostname,
      };
      if (cache && headKeys[url.pathname]) {
        const hit = await cache.match(new Request(headKeys[url.pathname])).catch(() => null);
        if (hit) { await hit.body?.cancel().catch(() => {});
          return new Response(null, {status: hit.status, headers: hit.headers}); }
      }
      return new Response(null, {headers: {...corsHeaders(),
        'Content-Type': 'application/json',
        'Cache-Control': 'public, max-age=15, s-maxage=30'}});
    }
    // F#100/F#99: server banner + kill switches for every client.
    if(url.pathname==='/app-config'&&request.method==='GET'){
      if(!(await allowRequest(request,env,'app-config',120)))
        return json({error:'Too many requests'},429,{'Retry-After':'60'});
      const controls=await loadAppControls(env);
      return publicJson(request,{ok:true,...controls},
        {'Cache-Control':'public, max-age=30, s-maxage=60, stale-while-revalidate=120'});
    }
    // F#75: in-app broken-line report (see docs/IMPROVEMENTS_BACKEND_API.md).
    if(url.pathname==='/reports'&&request.method==='POST'){
      return handleLineReport(request,env);
    }

    if(url.pathname==='/highlights'&&request.method==='GET'){
      if(!(await allowRequest(request,env,'public-highlights',40)))return json({error:'Too many requests'},429);
      if(!env.SUPABASE_URL)return json({error:'Highlights unavailable'},503);
      const controls=await loadAppControls(env);
      if(controls.kill_switches?.highlights?.disabled)
        return sourceDisabledResponse('highlights',controls);
      const target=new URL(env.SUPABASE_URL.replace(/\/+$/,'')+'/functions/v1/public-highlights');
      // B3-06: canonical cache-key params only. Equivalent spellings
      // (offset=007, query case/space variants, junk action values)
      // collapse to one upstream/cache entry instead of forking it.
      const action=['catalog','details'].includes(url.searchParams.get('action'))
        ? url.searchParams.get('action') : 'catalog';
      target.searchParams.set('action',action);
      const offsetRaw=url.searchParams.get('offset');
      if(offsetRaw!==null&&/^\d{1,5}$/.test(offsetRaw)&&Number(offsetRaw)<=15000)
        target.searchParams.set('offset',String(Number(offsetRaw)));
      const queryRaw=(url.searchParams.get('query')||'')
        .trim().replace(/\s+/g,' ').toLowerCase().slice(0,80);
      if(queryRaw)target.searchParams.set('query',queryRaw);
      const entryRaw=(url.searchParams.get('entry_id')||'').trim().slice(0,128);
      if(action==='details'&&entryRaw)target.searchParams.set('entry_id',entryRaw);
      // B-5: public refresh=1 is not forwarded; refresh stays admin/internal.
      const highlightsCacheKey = 'highlights:' + target.search;
      if (action !== 'details') {
        const cachedHighlights = completedCacheGet(highlightsCacheKey);
        if (cachedHighlights) return publicJson(request, cachedHighlights,
          {'Cache-Control':'public, max-age=30, s-maxage=60, stale-while-revalidate=120, stale-if-error=300'});
      }
      try{
        // B3-25: the gateway header proves this is the Worker, so the
        // function may return raw lines; they are re-wrapped below in
        // protected /p/ sessions and never reach the client raw.
        const gateway=env.PLAYBACK_BACKEND_SECRET?.trim();
        const loadHighlights = () => fetchJsonWithTimeout(target.toString(),
          {method:'GET',headers:{Accept:'application/json',
            ...(gateway?{'X-NCA-Playback-Gateway':gateway}:{})}},12000);
        const {data,status}= action === 'details' ? await loadHighlights()
          : await coalesceViewerLookup(env, highlightsCacheKey, loadHighlights);
        if(status===200&&action==='details'&&data?.entry?.lines){
          data.entry.lines=await protectedHighlightLines(
            data.entry.lines,env,url.origin,request);
        }
        if(status===200&&action!=='details') {
          completedCacheSet(highlightsCacheKey, data, 30000);
          return publicJson(request,data,{'Cache-Control':
            'public, max-age=30, s-maxage=60, stale-while-revalidate=120, stale-if-error=300'});
        }
        return json(data,status,{'Cache-Control':'no-store'});
      }catch(error){console.error(JSON.stringify(
        {event:'highlights_upstream_failed',category:error?.name||'Error'}));
        return json({error:'Highlights unavailable'},503,{'Cache-Control':'no-store'});}
    }

    if (url.pathname === "/admin/stream-detect-browser" && request.method === "POST") {
      const { handleBrowserStreamScan } =
        await import("./browser_stream_scanner.mjs");
      return handleBrowserStreamScan(request, env, { allowRequest });
    }

    if (url.pathname === "/admin/stream-detect" && request.method === "POST") {
      // Keep this dependency lazy: legacy worker route tests load the main
      // module from a data: URL, where relative imports are not resolvable.
      // Wrangler bundles this literal dynamic import for production.
      const { handleWebsiteStreamScan } =
        await import("./website_stream_scanner.mjs");
      return handleWebsiteStreamScan(request, env, { allowRequest });
    }

    const adminFunctionRoute = url.pathname.match(
      /^\/admin\/functions\/(football-fixtures|stream-health|soco-links|source-match-list|channel-source-sync|system-monitor|telegram-connect|viewer-notify|auto-match-channels)$/,
    );
    if (adminFunctionRoute && request.method === "POST") {
      return handleAdminFunction(request, adminFunctionRoute[1], env);
    }

    const protectedPlaybackRoute = url.pathname.match(
      /^\/p\/([A-Za-z0-9_-]+)(?:\/(.+))?$/,
    );
    // B3-52: ClearKey license is GET (iOS/web fetch) or POST (Media3)
    // only; HEAD on the license path is closed. Media HEAD stays open.
    if(protectedPlaybackRoute&&protectedPlaybackRoute[2]==='clearkey'
        &&request.method==='HEAD'){
      return json({error:'Method not allowed.'},405,
        {'Cache-Control':'no-store',Allow:'GET, POST'});
    }
    if (
      protectedPlaybackRoute &&
      (request.method === "GET" || request.method === "HEAD" ||
        (request.method === "POST" && protectedPlaybackRoute[2] === "clearkey"))
    ) {
      return handleProtectedPlayback(
        request,
        protectedPlaybackRoute[1],
        protectedPlaybackRoute[2] || null,
        env,
      );
    }

    const sourceStreamsRoute = url.pathname.match(
      /^\/sources\/(soco|yyzb|fawa|cola|arena|repository)\/streams$/,
    );
    if (sourceStreamsRoute && request.method === "POST") {
      if(sourceStreamsRoute[1]==='repository')return handleRepositorySource(request,env,url.origin,true);
      return handleSourceBrowserStreams(
        request,
        sourceStreamsRoute[1],
        env,
        url.origin,
      );
    }

    const teamLogo=url.pathname.match(/^\/team-logos\/(\d{1,12})$/);
    if (teamLogo && (request.method === 'GET' || request.method === 'HEAD')) {
      if (!(await allowRequest(request, env, 'team-logo', 180))) {
        return json({ error: 'Too many logo requests.' }, 429, { 'Cache-Control': 'no-store' });
      }
      return handleTeamLogo(request, teamLogo[1]);
    }
    const channelLogo = url.pathname.match(/^\/channel-logos\/([0-9a-fA-F-]{36})$/);
    if (channelLogo && ['GET', 'HEAD'].includes(request.method)) {
      return handleChannelLogo(request, channelLogo[1], env);
    }
    if (request.method !== "GET") {
      return json({ error: "Method not allowed." }, 405);
    }

    if (url.pathname === "/health") {
      return json({
        ok: true,
        service: "football-public-api",
        // Q3-8: stamped by the deploy workflow (--var BUILD_SHA) so
        // drift-check can compare deployed vs repo; null locally.
        sha: env.BUILD_SHA || null,
        now: new Date().toISOString(),
      });
    }

    if (url.pathname === "/matches") {
      return handleMatches(env, request, ctx);
    }

    if (url.pathname === "/channels") return handleChannels(env, request);
    const channelRoute = url.pathname.match(/^\/channels\/([0-9a-fA-F-]{36})\/streams$/);
    if (channelRoute) return handleChannelStreams(request, channelRoute[1], env, url.origin);

    if (url.pathname === "/tv-schedule") {
      return handleTvSchedule(request, env, url, ctx);
    }

    const sourceMatchesRoute = url.pathname.match(
      /^\/sources\/(soco|yyzb|fawa|cola|arena|repository)\/matches$/,
    );
    if (sourceMatchesRoute && request.method === "GET") {
      if(sourceMatchesRoute[1]==='repository')return handleRepositorySource(request,env,url.origin,false);
      return handleSourceBrowserMatches(
        request,
        sourceMatchesRoute[1],
        env,
      );
    }

    const streamRoute = url.pathname.match(
      /^\/matches\/([^/]+)\/streams$/,
    );
    if (streamRoute) {
      let matchId;
      try { matchId = decodeURIComponent(streamRoute[1]); }
      catch { return json({ error: "Invalid match id." }, 400); }
      return handleStreams(
        request,
        matchId,
        env,
        url.origin,
        ctx,
      );
    }

    return json({ error: "Not found." }, 404);
  },
};

function bypassPublicCache(request) {
  // Public catalogue data is identical for every caller: an Authorization
  // or Cookie header must not become a cache-bypass amplifier (B2-02).
  return request && (
    new URL(request.url).searchParams.get('fresh') === '1' ||
    /(?:^|,)\s*no-cache\b/i.test(request.headers.get('Cache-Control') || ''));
}
// Anonymous fresh fills get a small separate budget; over-budget fresh
// requests fall back to the normal cached catalogue instead of erroring,
// so loading stays fast and Supabase/guide origins are protected.
async function freshBypassAllowed(request, env, scope) {
  if (!bypassPublicCache(request)) return false;
  return allowRequest(request, env, scope + '-fresh', 6);
}

async function handleChannelLogo(request, id, env) {
  const cache = globalThis.caches?.default;
  const imageKey = new URL(request.url);
  imageKey.search = ''; // B3-12 unverified ?v= ignored in cache key
  const key = new Request(imageKey, {method: 'GET'});
  let failure = 'lookup_failed';
  try {
    const hit = cache && await cache.match(key);
    if (hit) {
      const hitEtag = hit.headers.get('ETag');
      if (hitEtag && ifNoneMatchHits(request, hitEtag)) {
        return new Response(null, {status: 304, headers: hit.headers});
      }
      return new Response(request.method === 'HEAD' ? null : hit.body, hit);
    }
    if (!(await allowRequest(request, env, 'channel-logo-miss', 300))) {
      return json({error: 'Too many logo requests'}, 429, {'Cache-Control':'no-store'});
    }
    // Select one saved public image, never a whole catalog per thumbnail.
    const url = new URL(env.SUPABASE_URL.trim().replace(/\/+$/, '') + '/rest/v1/channels');
    url.search = new URLSearchParams({select: 'image_url', id: 'eq.' + id,
      is_active: 'eq.true', limit: '1'}).toString();
    const {data} = await fetchJsonWithTimeout(url, {
      headers: {apikey: env.SUPABASE_PUBLISHABLE_KEY.trim(), Accept: 'application/json'},
    }, METADATA_TIMEOUT_MS);
    let source = new URL(data?.[0]?.image_url || '');
    if (source.hostname === 'nca-network-backup-test.vercel.app' &&
        source.pathname === '/api/channel-logo') {
      source = new URL(source.searchParams.get('url') || source.searchParams.get('v') || '');
    }
    if (source.protocol !== 'https:' || source.port || source.username || source.password ||
        !source.hostname.includes('.') || /^\d+(?:\.\d+){3}$/.test(source.hostname) ||
        source.hostname.includes(':') || /(?:^|\.)(?:localhost|local|internal|test|invalid)$/.test(source.hostname) ||
        source.hostname === 'nca-network-backup-test.vercel.app') {
      return json({error: 'Channel logo unavailable'}, 404, {'Cache-Control': 'no-store'});
    }
    // Workers supports manual/follow only. Reject redirects via status,
    // rather than the unsupported Fetch-standard redirect:error mode.
    failure = 'upstream_unavailable';
    const response = await fetch(source, {redirect: 'manual',
      headers: {Accept: 'image/png,image/jpeg,image/webp', 'User-Agent': 'Mozilla/5.0'},
      signal: AbortSignal.timeout(7500), cf: {cacheTtl: 3600, cacheEverything: true}});
    if (!response.ok || Number(response.headers.get('Content-Length') || 0) > 524288) {
      failure = response.ok ? 'image_too_large' : 'upstream_http_' + response.status;
      await response.body?.cancel(); throw Error('Image unavailable');
    }
    failure = 'invalid_image';
    const reader = response.body?.getReader();
    if (!reader) throw Error('Empty image');
    const chunks = []; let size = 0;
    try {
      while (true) {
        const {done, value} = await reader.read(); if (done) break;
        size += value.byteLength; if (size > 524288) throw Error('Image too large');
        chunks.push(value);
      }
    } finally { await reader.cancel().catch(() => {}); }
    const bytes = new Uint8Array(size); let offset = 0;
    for (const chunk of chunks) {bytes.set(chunk, offset); offset += chunk.length;}
    const type = [137,80,78,71,13,10,26,10].every((byte, index) => bytes[index] === byte) ? 'image/png' :
      bytes[0] === 255 && bytes[1] === 216 && bytes[2] === 255 ? 'image/jpeg' :
      new TextDecoder().decode(bytes.slice(0, 4)) === 'RIFF' &&
      new TextDecoder().decode(bytes.slice(8, 12)) === 'WEBP' ? 'image/webp' : null;
    if (!type) throw Error('Invalid image');
    const etag = await etagForBytes(bytes);
    const image = new Response(bytes, {headers: {...corsHeaders(),
      'Content-Type': type, 'X-Content-Type-Options': 'nosniff', ETag: etag,
      'Cache-Control': 'public, max-age=3600, s-maxage=3600, stale-while-revalidate=86400'}});
    if (cache) await cache.put(key, image.clone()).catch(() => {});
    if (ifNoneMatchHits(request, etag)) {
      return new Response(null, {status: 304, headers: image.headers});
    }
    return request.method === 'HEAD' ? new Response(null, image) : image;
  } catch (error) { return json({error: 'Channel logo unavailable', code: failure, category: error?.name || 'Error'}, 502, {'Cache-Control': 'no-store'}); }
}

async function handleTeamLogo(request,id){
 const cache=globalThis.caches?.default;
 const cacheKey=new Request('https://football-api.nyeinchanaung.us.ci/_team-logo/'+id);
 try{
  if(cache){const hit=await cache.match(cacheKey).catch(()=>null);
   if(hit){const etag=hit.headers.get('ETag');
    if(etag&&ifNoneMatchHits(request,etag))return new Response(null,{status:304,headers:hit.headers});
    return new Response(request.method==='HEAD'?null:hit.body,hit);}}
  if(request.method==='HEAD'){ // B-34 header-only probe; never fall through to GET download
   const probeKey=new Request('https://football-api.nyeinchanaung.us.ci/_team-logo-head/'+id);
   if(cache){const probeHit=await cache.match(probeKey).catch(()=>null);
    if(probeHit){await probeHit.body?.cancel().catch(()=>{});
     return new Response(null,{headers:probeHit.headers});}}
   const probe=await fetch('https://img.sofascore.com/api/v1/team/'+id+'/image',{method:'HEAD',
    headers:{Accept:'image/png,image/webp,image/jpeg'},redirect:'manual',signal:AbortSignal.timeout(6000)});
   await probe.body?.cancel();
   if(!probe.ok)return json({error:'Team logo unavailable'},502,{'Cache-Control':'no-store'});
   const probeHeaders={...corsHeaders(),
    'Content-Type':probe.headers.get('Content-Type')||'image/png',
    'Cache-Control':'public, max-age=3600, s-maxage=3600'};
   if(cache)await cache.put(probeKey,new Response('',{headers:probeHeaders})).catch(()=>{});
   return new Response(null,{headers:probeHeaders});
  }
  const response=await fetch('https://img.sofascore.com/api/v1/team/'+id+'/image',{
   headers:{Accept:'image/png,image/webp,image/jpeg', 'User-Agent':'Mozilla/5.0'},redirect:'manual',
   signal:AbortSignal.timeout(6000),cf:{cacheTtl:86400,cacheEverything:true}});
  const type=response.headers.get('Content-Type')||'';
  if(!response.ok||!/^image\/(png|jpe?g|webp|gif)(?:;|$)/i.test(type)){await response.body?.cancel();throw Error('Unavailable image');}
  const reader=response.body.getReader(),chunks=[];let size=0;
  try{while(true){const {done,value}=await reader.read();if(done)break;size+=value.length;if(size>256*1024)throw Error('Image exceeds budget');chunks.push(value);}}
  finally{await reader.cancel().catch(()=>{});}
  const bytes=new Uint8Array(size);let offset=0;for(const chunk of chunks){bytes.set(chunk,offset);offset+=chunk.length;}
  const etag=await etagForBytes(bytes);
  const headers={...corsHeaders(),'Content-Type':type,ETag:etag,'Cache-Control':'public, max-age=86400, s-maxage=86400, stale-while-revalidate=86400'};
  if(cache)await cache.put(cacheKey,new Response(bytes,{headers})).catch(()=>{});
  if(ifNoneMatchHits(request,etag))return new Response(null,{status:304,headers});
  return new Response(request.method==='HEAD'?null:bytes,{headers});
 }catch{return json({error:'Team logo unavailable'},502,{'Cache-Control':'no-store'});}
}

async function handleRepositorySource(request,env,publicOrigin,streamsOnly){
 const killed=await sourceKillSwitch(env,'repository');if(killed)return killed;
 if(!(await allowRequest(request,env,streamsOnly?'repository-lines':'repository-matches',streamsOnly?30:20)))return json({error:'Too many requests'},429);
 const base=env.SUPABASE_URL?.trim(),key=env.SUPABASE_PUBLISHABLE_KEY?.trim(),secret=env.PLAYBACK_BACKEND_SECRET?.trim();
 if(!base||!key||!secret)return json({error:'Live 2 is not configured'},503);
 let entry=null;
 try{
  if(streamsOnly){
   const input=JSON.parse(await readBoundedText(request,8192));entry=input.source_id??input.schedule_id??input.room_num;
   if(typeof entry!=='string'||!/^repo:match:[a-f\d]{28}$/.test(entry))return json({error:'Invalid Live 2 fixture'},400);
  }
  const params=new URL(request.url).searchParams;
  const paging=!streamsOnly&&['date','limit','offset'].some(name=>params.has(name));
  const date=params.get('date'),limit=params.get('limit')??'150',offset=params.get('offset')??'0';
  if(paging&&((date!==null&&(!/^\d{4}-\d{2}-\d{2}$/.test(date)||
      !Number.isFinite(Date.parse(date))||new Date(date).toISOString().slice(0,10)!==date))||
      !/^\d{1,3}$/.test(limit)||Number(limit)<1||Number(limit)>200||
      !/^\d{1,5}$/.test(offset)||Number(offset)>15000)){
   return json({error:'Invalid Live 2 page'},400,{'Cache-Control':'no-store'});
  }
  const rpc=paging?'get_repository_catalog_page_for_gateway':'get_repository_metadata_for_gateway';
  const argumentsForRpc=paging?{p_date:date,p_limit:Number(limit),p_offset:Number(offset),p_secret:secret}:{p_entry_id:entry,p_secret:secret};
  // B-7: 15s completed cache + single-flight for the catalogue;
  // fresh bypass only inside the small fresh budget.
  const repoFresh = !streamsOnly && await freshBypassAllowed(request, env, 'repository-matches');
  const repoCacheKey = 'repository-matches:' + (paging ? [date,limit,offset].join(':') : 'all');
  let data = (!streamsOnly && !repoFresh) ? completedCacheGet(repoCacheKey) : null;
  if (!data) {
   const loadRepo = async () => (await fetchJsonWithTimeout(base.replace(/\/$/,'')+'/rest/v1/rpc/'+rpc,{
    method:'POST',headers:{apikey:key,Accept:'application/json','Content-Type':'application/json'},
    body:JSON.stringify(argumentsForRpc)},METADATA_TIMEOUT_MS)).data;
   data = streamsOnly ? await loadRepo()
     : await coalesceViewerLookup(env, repoCacheKey, loadRepo);
   if (!streamsOnly && Array.isArray(data?.matches))
     completedCacheSet(repoCacheKey, data, 15000);
  }
  if(streamsOnly){
   if(!data?.match_valid)return json({error:'Live 2 fixture unavailable'},404,{'Cache-Control':'no-store'});
   const streams=await protectedClientLinks(Array.isArray(data.streams)?data.streams:[],env,publicOrigin,request);
   return json({ok:true,source:'repository',streams,stream_count:streams.length},200,{'Cache-Control':'no-store'});
  }
  if(!Array.isArray(data?.matches))throw Error('Invalid Live 2 catalogue');
  const fresh=repoFresh;
  return publicJson(request,{ok:true,source:'repository',matches:data.matches,results:data.matches.length,
   ...(paging?{next_offset:data.next_offset}:{})},{'Cache-Control':fresh?'no-store':'public, max-age=15, s-maxage=30, stale-while-revalidate=60'});
 }catch{return json({error:'Live 2 is temporarily unavailable'},502,{'Cache-Control':'no-store'});}
}

async function handleSupabaseRelay(request, env) {
  const base = env.SUPABASE_URL?.trim() || "";
  const publishableKey = env.SUPABASE_PUBLISHABLE_KEY?.trim() || "";
  const incoming = new URL(request.url);

  if (!base) {
    return json({ error: "Supabase relay is not configured." }, 503, {
      "Cache-Control": "no-store",
    });
  }

  if (request.method === "OPTIONS") {
    return new Response(null, {
      status: 204,
      headers: supabaseCorsHeaders(request),
    });
  }

  if (incoming.pathname === "/health") {
    // B-10: cached + rate-limited; not an unauthenticated upstream probe.
    const cachedHealth = completedCacheGet('supabase-relay-health');
    if (cachedHealth) return json({...cachedHealth, now: new Date().toISOString()},
      cachedHealth.ok ? 200 : 502, {"Cache-Control": "no-store"});
    if (!(await allowRequest(request, env, 'supabase-relay-health', 60)))
      return json({error: 'Too many requests.'}, 429,
        {"Cache-Control": "no-store", "Retry-After": "60"});
    if (!publishableKey) {
      return json({ error: "Supabase publishable key is not configured." }, 503, {
        "Cache-Control": "no-store",
      });
    }

    try {
      // The REST root is an OpenAPI endpoint and can return 401 for a valid
      // publishable key. Probe Auth health instead of declaring that healthy.
      const upstream = new URL(base.replace(/\/+$/, "") + "/auth/v1/health");
      const { status } = await fetchJsonWithTimeout(upstream, {
        method: "GET",
        headers: {
          apikey: publishableKey,
          Accept: "application/json",
        },
        redirect: "follow",
      }, 2500);
      completedCacheSet('supabase-relay-health',
        {ok: true, service: "supabase-relay", upstream_status: status}, 12000);
      return json({
        ok: true,
        service: "supabase-relay",
        upstream_status: status,
        now: new Date().toISOString(),
      }, 200, {
        "Cache-Control": "no-store",
      });
    } catch (error) {
      completedCacheSet('supabase-relay-health', {ok: false,
        service: "supabase-relay",
        error: "Supabase relay upstream is unreachable."}, 8000);
      return json({
        ok: false,
        service: "supabase-relay",
        error: "Supabase relay upstream is unreachable.",
      }, 502, { "Cache-Control": "no-store" });
    }
  }

  const allowed =
    incoming.pathname.startsWith("/auth/v1/") ||
    incoming.pathname === "/auth/v1" ||
    incoming.pathname.startsWith("/rest/v1/") ||
    incoming.pathname === "/rest/v1" ||
    incoming.pathname.startsWith("/functions/v1/") ||
    incoming.pathname === "/functions/v1" ||
    incoming.pathname.startsWith("/realtime/v1/") ||
    incoming.pathname === "/realtime/v1" ||
    incoming.pathname.startsWith("/storage/v1/") ||
    incoming.pathname === "/storage/v1";

  if (!allowed) {
    return json({ error: "Supabase relay route not found." }, 404, {
      "Cache-Control": "no-store",
    });
  }

  const upstream = new URL(
    base.replace(/\/+$/, "") + incoming.pathname + incoming.search,
  );

  const checkedAuth = request.method === "POST" && (
    /^\/auth\/v1\/(?:signup|otp|verify|recover|resend)$/.test(incoming.pathname) ||
    (incoming.pathname === "/auth/v1/token" && incoming.searchParams.get("grant_type") !== "refresh_token")
  );
  const clientAddress = request.headers.get("CF-Connecting-IP")?.trim();
  const relay429 = (message) => new Response(JSON.stringify({ error: message }), {
    status: 429,
    headers: { ...supabaseCorsHeaders(request), "Content-Type": "application/json",
      "Cache-Control": "no-store", "Retry-After": "60" },
  });
  if (checkedAuth) {
    // Per-account bucket first: credential stuffing against one account is
    // capped even when many legitimate no-VPN users share one relay egress
    // IP, and the shared IP bucket is relay-aware (see allowRequest).
    const account = await relayAuthAccount(request);
    if (account && !(await allowRequest(request, env, "relay-auth-account", 12, account))) {
      return relay429("Too many authentication requests for this account.");
    }
    if (!(await allowRequest(request, env, "relay-auth", clientAddress ? 48 : 160))) {
      return relay429("Too many authentication requests.");
    }
  } else {
    // Bound the whole relay surface, generously: normal app polling stays
    // far below these per-IP ceilings, bulk abuse does not.
    const surface = incoming.pathname.split("/")[1] || "relay";
    const write = !["GET", "HEAD"].includes(request.method);
    const isRefresh = request.method === "POST" &&
      incoming.pathname === "/auth/v1/token" &&
      incoming.searchParams.get("grant_type") === "refresh_token";
    const limit = isRefresh ? 120 : surface === "functions" ? 180 : surface === "realtime" ? 120
      : write ? 300 : 900;
    const scope = isRefresh ? "relay-auth-refresh"
      : "relay-" + surface + (write ? "-write" : "");
    if (!(await allowRequest(request, env, scope, limit))) {
      return relay429("Too many backend requests. Try again shortly.");
    }
  }

  // B2-20: route-specific request-body caps. Declared length is checked
  // here; streamed bytes are counted in the transform below so chunked
  // bodies cannot bypass the cap. Storage uploads keep their larger cap.
  const relaySurface = incoming.pathname.split("/")[1] || "";
  // B3-14: auth bodies are small; a 16KB cap stops padding past the
  // per-account identity read.
  const requestBodyCap = relaySurface === "storage" ? 25 * 1024 * 1024
    : relaySurface === "auth" ? 16 * 1024 : 2 * 1024 * 1024;
  if (!["GET", "HEAD"].includes(request.method) &&
      Number(request.headers.get("Content-Length") || 0) > requestBodyCap) {
    return new Response(JSON.stringify({ error: "Request body is too large." }), {
      status: 413,
      headers: { ...supabaseCorsHeaders(request), "Content-Type": "application/json", "Cache-Control": "no-store" },
    });
  }

  // B3-15: allowlist forwarded headers per surface (no cookies/cf-*/sec-*
  // smuggling); WebSocket handshake headers only on realtime.
  const headers = new Headers();
  for (const name of ["accept", "authorization", "apikey", "content-type", "prefer",
    "range", "x-client-info", "x-supabase-api-version", "accept-profile",
    "content-profile", "x-upsert", "if-match", "if-none-match", "if-range",
    "if-modified-since", "if-unmodified-since", "cache-control", "origin",
    "accept-language"]) {
    const value = request.headers.get(name);
    if (value) headers.set(name, value.slice(0, 2048));
  }
  const isWebSocketRequest = request.headers.get("Upgrade")?.toLowerCase() === "websocket";
  if (isWebSocketRequest && relaySurface === "realtime") {
    for (const name of ["sec-websocket-key", "sec-websocket-version",
      "sec-websocket-protocol", "sec-websocket-extensions"]) {
      const value = request.headers.get(name);
      if (value) headers.set(name, value.slice(0, 512));
    }
    headers.set("Upgrade", "websocket");
    headers.set("Connection", "Upgrade");
  }
  if (clientAddress) headers.set("X-Forwarded-For", clientAddress);
  headers.set("X-Forwarded-Host", incoming.host);
  headers.set("X-Forwarded-Proto", "https");

  let upstreamResponse;
  const isWebSocket = isWebSocketRequest;
  if (isWebSocket && relaySurface !== "realtime") {
    return json({ error: "WebSocket is only available on realtime." }, 400,
      { "Cache-Control": "no-store" });
  }
  // B3-15: per-IP concurrent WebSocket cap (per-isolate, no KV).
  let wsRelease = null;
  if (isWebSocket) {
    const wsKey = clientAddress || "unknown";
    const active = (WS_CONNECTIONS.get(wsKey) || 0);
    if (active >= 20) return relay429("Too many realtime connections.");
    WS_CONNECTIONS.set(wsKey, active + 1);
    let wsReleased = false;
    const wsTimer = setTimeout(() => wsRelease(), 2 * 60 * 60 * 1000);
    wsRelease = () => {
      if (wsReleased) return;
      wsReleased = true;
      clearTimeout(wsTimer);
      const next = (WS_CONNECTIONS.get(wsKey) || 1) - 1;
      if (next <= 0) WS_CONNECTIONS.delete(wsKey); else WS_CONNECTIONS.set(wsKey, next);
    };
  }
  // Header deadline per surface (B2-20): admin functions and password
  // sign-in legitimately run long; REST/auth reads must not hang forever.
  const relayController = new AbortController();
  const headerTimeoutMs = relaySurface === "functions" ? 60000
    : relaySurface === "auth" ? 45000
    : relaySurface === "storage" ? 60000 : 30000;
  const relayTimer = isWebSocket ? null
    : setTimeout(() => relayController.abort(), headerTimeoutMs);
  try {
    if (isWebSocket) {
      upstreamResponse = await fetch(new Request(upstream.toString(), { headers }));
    } else {
      const init = {
        method: request.method,
        headers,
        redirect: "manual",
        signal: AbortSignal.any([request.signal, relayController.signal]),
      };
      if (request.method !== "GET" && request.method !== "HEAD" && request.body) {
        if (relaySurface === "storage") {
          init.body = countRelayBytes(request.body, requestBodyCap, relayController);
          init.duplex = "half";
        } else {
          // Buffer at most the 2MB cap: chunked bodies are counted here
          // and rejected before any upstream work happens.
          try {
            init.body = await readBoundedBytes(request, requestBodyCap,
              AbortSignal.any([request.signal, relayController.signal]));
          } catch (error) {
            if (relayTimer) clearTimeout(relayTimer);
            const tooLarge = error instanceof RangeError;
            return new Response(JSON.stringify({
              error: tooLarge ? "Request body is too large." : "Could not read request body.",
            }), { status: tooLarge ? 413 : 400, headers: {
              ...supabaseCorsHeaders(request), "Content-Type": "application/json", "Cache-Control": "no-store",
            }});
          }
        }
      }
      upstreamResponse = await fetch(new Request(upstream.toString(), init));
    }
  } catch (_) {
    if (relayTimer) clearTimeout(relayTimer);
    if (wsRelease) wsRelease();
    return json({
      error: relayController.signal.aborted
        ? "Supabase relay upstream timed out."
        : "Supabase relay upstream is unreachable.",
    }, relayController.signal.aborted ? 504 : 502, { "Cache-Control": "no-store" });
  }

  // WebSocket upgrade responses must pass through untouched.
  if (upstreamResponse.status === 101) {
    // B-11: release the slot when the socket actually closes/errors,
    // not only after the 2h accounting timeout.
    const socket = upstreamResponse.webSocket;
    if (socket && wsRelease) {
      socket.addEventListener('close', wsRelease);
      socket.addEventListener('error', wsRelease);
    }
    return upstreamResponse;
  }
  if (wsRelease) wsRelease(); // B-11 non-101: no socket, free the slot

  if (relayTimer) clearTimeout(relayTimer); // B3-13 header timer ends at headers
  const outHeaders = new Headers(upstreamResponse.headers);
  if (relaySurface !== "auth") outHeaders.delete("Set-Cookie");
  for (const name of ["connection", "keep-alive", "transfer-encoding", "te", "trailer", "upgrade"]) outHeaders.delete(name);
  for (const [name, value] of Object.entries(
    supabaseCorsHeaders(request),
  )) {
    outHeaders.set(name, value);
  }

  const location = outHeaders.get("Location");
  if (location) {
    try {
      const parsed = new URL(location);
      const upstreamOrigin = new URL(base).origin;
      if (parsed.origin === upstreamOrigin) {
        parsed.protocol = incoming.protocol;
        parsed.host = incoming.host;
        outHeaders.set("Location", parsed.toString());
      }
    } catch (_) {}
  }

  outHeaders.set("Cache-Control", "no-store");

  if (request.method === "HEAD" || !upstreamResponse.body) {
    if (relayTimer) clearTimeout(relayTimer);
    await upstreamResponse.body?.cancel().catch(() => {});
    return new Response(null, {
      status: upstreamResponse.status,
      statusText: upstreamResponse.statusText,
      headers: outHeaders,
    });
  }
  // Slow-body deadline: headers arriving does not grant an unbounded
  // trickle. Storage downloads get the longest window.
  const bodyDeadlineMs = relaySurface === "storage" ? 180000 : 90000;
  const body = countRelayBytes(upstreamResponse.body,
    relaySurface === "storage" ? 64 * 1024 * 1024 : 16 * 1024 * 1024,
    relayController, Date.now() + bodyDeadlineMs, relayTimer);
  return new Response(body, {
    status: upstreamResponse.status,
    statusText: upstreamResponse.statusText,
    headers: outHeaders,
  });
}

// Counting transform for relay bodies: enforces byte cap and an absolute
// deadline while streaming (never buffers). On breach it aborts upstream.
function countRelayBytes(body, cap, controller, deadline = null, timer = null, idleMs = 30000) {
  const reader = body.getReader();
  let size = 0;
  let idleTimer = null; // B-18 one reused timer, cleared/rearmed per chunk
  return new ReadableStream({
    async pull(stream) {
      try {
        if (deadline && Date.now() > deadline) throw new Error("Relay body deadline exceeded.");
        // B3-13: idle-progress deadline, rearmed by every chunk; a
        // progressing body is not cut by the header timer.
        const { done, value } = await Promise.race([reader.read(),
          new Promise((_, reject) => {
            clearTimeout(idleTimer);
            idleTimer = setTimeout(
              () => reject(new Error("Relay body idle timeout.")), idleMs);
          })]);
        clearTimeout(idleTimer);
        if (done) {
          if (timer) clearTimeout(timer);
          stream.close();
          return;
        }
        size += value.byteLength;
        if (size > cap) throw new Error("Relay body exceeds size limit.");
        stream.enqueue(value);
      } catch (error) {
        clearTimeout(idleTimer);
        if (timer) clearTimeout(timer);
        controller?.abort();
        await reader.cancel().catch(() => {});
        stream.error(error);
      }
    },
    cancel(reason) {
      clearTimeout(idleTimer);
      if (timer) clearTimeout(timer);
      controller?.abort();
      return reader.cancel(reason).catch(() => {});
    },
  });
}

const RELAY_CORS_ORIGINS = new Set([
  "https://nyeinchanaung75299-eng.github.io",
  "https://nca-network-backup-test.vercel.app",
  "https://football-api.nyeinchanaung.us.ci",
  "https://supabase-api.nyeinchanaung.us.ci",
]);
function supabaseCorsHeaders(request) {
  // B2-20: reflect only known web origins. Other browser origins get a
  // plain wildcard (no credentials are ever allowed), so arbitrary sites
  // cannot drive credentialed relay traffic through visitor browsers.
  const origin = request.headers.get("Origin") || "";
  const allowedOrigin = RELAY_CORS_ORIGINS.has(origin) ? origin : "*";
  const knownHeaders = new Set(["authorization", "content-type", "apikey", "x-client-info",
    "x-supabase-api-version", "prefer", "range", "content-profile", "accept-profile",
    "x-upsert", "if-match", "if-none-match", "cache-control"]);
  const requested = (request.headers.get("Access-Control-Request-Headers") || "")
    .split(",").map(h => h.trim()).filter(h => knownHeaders.has(h.toLowerCase()));
  const requestedHeaders = requested.length ? requested.join(", ")
    : "Authorization, Content-Type, apikey, x-client-info, x-supabase-api-version, Prefer, Range, Content-Profile, Accept-Profile";
  return {
    "Access-Control-Allow-Origin": allowedOrigin,
    "Access-Control-Allow-Methods":
      "GET,HEAD,POST,PUT,PATCH,DELETE,OPTIONS",
    "Access-Control-Allow-Headers": requestedHeaders,
    "Access-Control-Expose-Headers":
      "Content-Length, Content-Range, Accept-Ranges, Location, Preference-Applied, X-Supabase-Api-Version",
    "Access-Control-Max-Age": "86400",
    "Vary": "Origin",
    "X-Content-Type-Options": "nosniff",
    "Referrer-Policy": "no-referrer",
  };
}

async function handleAdminFunction(request, functionName, env) {
  const base = env.SUPABASE_URL?.trim() || "";
  const key = env.SUPABASE_PUBLISHABLE_KEY?.trim() || "";
  const authorization = request.headers.get("Authorization")?.trim() || "";

  if (!base || !key) {
    return json({ error: "Backend gateway is not configured." }, 503);
  }
  if (!authorization.startsWith("Bearer ")) {
    return json({ error: "Authentication required." }, 401, {
      "Cache-Control": "no-store",
    });
  }
  // B3-16: per-admin (token identity) + per-IP limits.
  const adminIdentity = "admin:" + authorization.slice(7); // B-2 full token, hashed in allowRequest
  if (!(await allowRequest(request, env, "admin-function", 60, adminIdentity)) ||
      !(await allowRequest(request, env, "admin-function-ip", 120))) {
    return json({ error: "Too many Admin requests. Try again shortly." }, 429, {
      "Cache-Control": "no-store", "Retry-After": "60",
    });
  }

  const upstream = new URL(
    base.replace(/\/+$/, "") + "/functions/v1/" + functionName,
  );
  // B3-16: preserve allowlisted query params instead of dropping all.
  let copiedParams = 0;
  for (const [name, value] of new URL(request.url).searchParams) {
    if (copiedParams >= 8) break;
    if (/^[a-z_]{1,32}$/.test(name) && value.length <= 128) {
      upstream.searchParams.set(name, value); copiedParams += 1;
    }
  }
  const noStore = { "Cache-Control": "no-store" };
  if (Number(request.headers.get("Content-Length")) > MAX_ADMIN_REQUEST_BYTES) {
    return json({ error: "Request body is too large." }, 413, noStore);
  }
  let body;
  try {
    body = await readBoundedText(request, MAX_ADMIN_REQUEST_BYTES, AbortSignal.timeout(10000));
  } catch (error) {
    if (error instanceof RangeError) {
      return json({ error: "Request body is too large." }, 413, noStore);
    }
    if (error?.name === "TimeoutError") {
      return json({ error: "Request body timed out." }, 408, noStore);
    }
    return json({ error: "Could not read request body." }, 400, noStore);
  }

  let upstreamResponse;
  try {
    upstreamResponse = await fetch(upstream, {
      method: "POST",
      headers: {
        apikey: key,
        Authorization: authorization,
        "Content-Type": request.headers.get("Content-Type") || "application/json",
        Accept: "application/json",
      },
      body,
      signal: AbortSignal.timeout(ADMIN_UPSTREAM_TIMEOUT_MS),
    });
  } catch (_) {
    return json({ error: "Backend function is temporarily unreachable." }, 502, {
      "Cache-Control": "no-store",
    });
  }

  const headers = new Headers(upstreamResponse.headers);
  for (const [name, value] of Object.entries(corsHeaders())) headers.set(name, value);
  headers.set("Cache-Control", "no-store");
  headers.delete("Content-Length");
  // B3-16: cap admin response bytes while streaming.
  const cappedBody = upstreamResponse.body
    ? countRelayBytes(upstreamResponse.body, 8 * 1024 * 1024, null, Date.now() + 90000)
    : null;
  return new Response(cappedBody, {
    status: upstreamResponse.status,
    headers,
  });
}

const MATCHES_CACHE_TTL_SECONDS = 12;
async function handleMatches(env, request, ctx) {
  // Public catalogue only (no stream URLs/keys): a short edge cache with
  // stale-while-revalidate cuts Supabase reads and no-VPN latency. Explicit
  // fresh/no-cache/authenticated requests always bypass it.
  const cache = globalThis.caches?.default;
  const bypass = await freshBypassAllowed(request, env, 'matches-catalog');
  const cacheKey = new Request(
    "https://football-api.nyeinchanaung.us.ci/_matches-catalog/" +
    new URL(env.SUPABASE_URL || "https://unconfigured.invalid").hostname);
  // B3-09: cache hits do not consume the limiter and honour If-None-Match.
  if (cache && !bypass) {
    try {
      const hit = await cache.match(cacheKey);
      if (hit) {
        const etag = hit.headers.get("ETag");
        if (etag && ifNoneMatchHits(request, etag)) {
          hit.body?.cancel().catch(() => {}); // never await a tee-branch cancel
          return new Response(null, { status: 304, headers: hit.headers });
        }
        return hit;
      }
    } catch (_) {}
  }
  if (!(await allowRequest(request, env, 'matches-catalog', 90))) {
    return json({ error: "Too many requests." }, 429, { "Retry-After": "60", "Cache-Control": "no-store" });
  }
  try {
    const [loaded, combat] = await Promise.all([loadMatchRows(env), loadCombatSchedule(env)]);
    const rows = loaded.source === 'supabase' ? [...loaded.rows, ...combat] : loaded.rows;
    const matches = rows
      .map((raw) => sanitizeMatchMetadata(raw))
      .sort(compareMatches);

    const response = await publicJson(request, {
      ok: true,
      source: loaded.source,
      truncated: loaded.truncated === true, // B3-10
      ...(loaded.stale ? {mirror_stale: true} : {}),
      matches,
      generated_at: new Date().toISOString(),
    }, { "Cache-Control": bypass
      ? "no-store, max-age=0"
      : "public, max-age=" + MATCHES_CACHE_TTL_SECONDS +
        ", s-maxage=" + MATCHES_CACHE_TTL_SECONDS +
        ", stale-while-revalidate=30, stale-if-error=120" });
    if (response.status === 304) return response;
    if (cache && !bypass) {
      const store = cache.put(cacheKey, response.clone()).catch(() => {});
      if (ctx?.waitUntil) ctx.waitUntil(store); else await store;
    }
    return response;
  } catch (_) {
    return json({ error: "Match catalogue is temporarily unavailable." },
      502, { "Cache-Control": "no-store, max-age=0" });
  }
}

async function invokeViewerSourceFunction(env, body) {
  return coalesceViewerLookup(env, 'source:' + JSON.stringify(body),
    () => invokeViewerSourceFunctionOnce(env, body));
}

async function invokeViewerSourceFunctionOnce(env, body) {
  const base = env.SUPABASE_URL?.trim() || "";
  const key = env.SUPABASE_PUBLISHABLE_KEY?.trim() || "";
  const gateway = body.action === "streams" ? env.PLAYBACK_BACKEND_SECRET?.trim() : null;
  if (!base || !key) {
    throw new Error("Source browser backend is not configured.");
  }

  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), body.source === 'cola' ? 30000 : 16000);
  try {
    const response = await fetch(
      base.replace(/\/+$/, "") + "/functions/v1/soco-links",
      {
        method: "POST",
        headers: {
          apikey: key,
          "Content-Type": "application/json",
          Accept: "application/json",
          ...(gateway ? { "X-NCA-Playback-Gateway": gateway } : {}),
        },
        body: JSON.stringify({
          ...body,
          viewer_public: true,
        }),
        signal: controller.signal,
      },
    );

    const text = await readBoundedText(response, MAX_METADATA_BYTES);
    let payload = null;
    try {
      payload = text ? JSON.parse(text) : null;
    } catch (_) {
      payload = { error: text || "Invalid source browser response." };
    }

    if (!response.ok) {
      const detail =
        payload && typeof payload === "object" && payload.error
          ? String(payload.error)
          : "Source browser upstream unavailable.";
      const error = new Error(detail);
      error.status = response.status;
      throw error;
    }
    return payload;
  } finally {
    clearTimeout(timer);
    controller.abort();
  }
}

async function handleSourceBrowserMatches(request, source, env) {
  const killed = await sourceKillSwitch(env, source); if (killed) return killed;
  // fresh=1/no-cache bypasses the completed-result cache and the Soco
  // KV snapshot under the same small fresh budget as other catalogues;
  // over-budget fresh requests serve the normal cached catalogue.
  const fresh = await freshBypassAllowed(request, env, "source-matches-" + source);
  const cachedPayload = fresh ? null : completedCacheGet("src-matches:" + source);
  if (!cachedPayload && !(await allowRequest(request, env, "source-matches-" + source, 20))) {
    return json({ error: "Too many source requests. Try again shortly." }, 429, {
      "Retry-After": "60",
      "Cache-Control": "no-store, max-age=0",
    });
  }

  try {
    let payload = cachedPayload;
    if(!payload && !fresh && source==='soco' && env.SOURCE_SNAPSHOTS){
      const {readSocoSnapshot}=await import('./soco_snapshot.mjs');
      payload=await readSocoSnapshot(env);
    }
    try {
      payload ??= await invokeViewerSourceFunction(env, {action: "matches", source});
    } catch (error) {
      if (source !== 'soco') throw error;
      // The source function can fail while the same
      // fixed public catalog remains reachable through another network.
      // Parse/whitelist metadata here; never relay raw provider payloads.
      const {socoCatalog} = await import('./soco_catalog.mjs');
      const response = await fetch('https://json.vnres.co/matches.json', {
        headers: {Accept:'application/javascript,application/json', 'User-Agent':'Mozilla/5.0'},
        redirect:'manual', signal:AbortSignal.timeout(7000),
        cf:{cacheTtl:15,cacheEverything:true},
      });
      if (!response.ok) {await response.body?.cancel(); throw error;}
      payload = socoCatalog(await readBoundedText(response, 6*1024*1024));
    }
    if (!cachedPayload) completedCacheSet("src-matches:" + source, payload, 20000);
    const matches = Array.isArray(payload?.matches) ? payload.matches : [];
    return publicJson(request, {
      ok: true,
      source,
      matches,
      results: matches.length,
      generated_at: payload?.generated_at || new Date().toISOString(),
    }, { "Cache-Control": fresh ? "no-store, max-age=0"
      : "public, max-age=15, s-maxage=30, stale-while-revalidate=60, stale-if-error=300" });
  } catch (error) {
    return json({ error: "Source catalogue is temporarily unavailable." },
      Number(error?.status) || 502, {
      "Cache-Control": "no-store, max-age=0",
    });
  }
}

async function handleSourceBrowserStreams(request, source, env, publicOrigin) {
  const killed = await sourceKillSwitch(env, source); if (killed) return killed;
  if (!(await allowRequest(request, env, "source-streams-" + source, 30))) {
    return json({error: "Too many source requests."}, 429,
      {"Retry-After": "60", "Cache-Control": "no-store"});
  }
  let input = {};
  try {
    input = JSON.parse(await readBoundedText(request, 16384) || "{}");
    if (!input || typeof input !== "object" || Array.isArray(input)) input = {};
  } catch (error) {
    if (error instanceof RangeError) {
      return json({error: "Request body is too large."}, 413,
        {"Cache-Control": "no-store"});
    }
    input = {};
  }
  const streamsKeyDigest = await crypto.subtle.digest('SHA-256',
    new TextEncoder().encode(JSON.stringify([
      input?.room_num ?? null, input?.schedule_id ?? null, input?.source_id ?? null,
      input?.anchor_name ?? null,
      typeof input?.page_url === 'string' ? input.page_url.trim().slice(0, 2048) : null])));
  const streamsCacheKey = "src-streams:" + source + ":" +
    bytesToBase64Url(new Uint8Array(streamsKeyDigest));
  try {
    let payload = completedCacheGet(streamsCacheKey);
    const streamsCacheHit = Boolean(payload);
    payload ??= await invokeViewerSourceFunction(env, {
      action: "streams", source,
      room_num: input?.room_num ?? null,
      schedule_id: input?.schedule_id ?? null,
      page_url: input?.page_url ?? null,
      source_id: input?.source_id ?? null,
      anchor_name: input?.anchor_name ?? null,
      skip_probe: true,
    });
    if (!streamsCacheHit) completedCacheSet(streamsCacheKey, payload, 12000); // B2-1 hit must not reset TTL
    const candidates = Array.isArray(payload?.lines) ? payload.lines : [];
    const room = String(input?.room_num || "room");
    const anchor = String(input?.anchor_name || "").trim();
    const normalized = candidates.map((line, index) => ({
      id: String(line?.id || source + ":" +
        String(input?.schedule_id || "match") + ":" + room + ":" + index),
      label: anchor ? anchor + " • " + String(line?.label || ("Line " + (index + 1)))
        : line?.label || ("Line " + (index + 1)),
      resolution: line?.resolution || "Auto",
      stream_type: line?.stream_type || "auto",
      stream_url: line?.url || line?.stream_url || "",
      referer: line?.referer || "", origin: line?.origin || "",
      key_id: null, key_data: null, use_webview: false,
      is_active: true, priority: Number(line?.priority || 100),
      available_from: null, expires_at: line?.expires_at || null,
      health_status: line?.health_status || "unknown",
    }));
    const streams = await protectedClientLinks(normalized, env, publicOrigin, request);
    return json({ok: true, source, streams, stream_count: streams.length,
      live_status: payload?.live_status ?? null,
      generated_at: new Date().toISOString()}, 200,
      {"Cache-Control": "no-store, max-age=0"});
  } catch (error) {
    return json({error: "Source streams are temporarily unavailable."},
      Number(error?.status) || 502, {"Cache-Control": "no-store, max-age=0"});
  }
}

async function handleStreams(request, matchId, env, publicOrigin, ctx = null) {
  if (!/^(?:[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}|[0-9a-f]{16,64})$/i.test(matchId)) {
    return json({ error: "Invalid match id." }, 400);
  }

  const base = env.SUPABASE_URL?.trim() || "";
  const key = env.SUPABASE_PUBLISHABLE_KEY?.trim() || "";
  const backendSecret = env.PLAYBACK_BACKEND_SECRET?.trim() || "";
  if (!base || !key || !backendSecret) {
    return json({ error: "Protected playback is not configured." }, 503, {
      "Cache-Control": "no-store, max-age=0",
    });
  }

  if (!(await allowRequest(request, env, "stream-list", 30))) {
    return json(
      { error: "Too many stream requests. Please try again shortly." },
      429,
      {
        "Cache-Control": "no-store, max-age=0",
        "Retry-After": "60",
      },
    );
  }

  try {
    let metadata = await loadStreamMetadata(env, matchId);
    if (metadata.match_valid && metadata.imported_sources?.length) {
      const {refreshImportedSources}=await import('./imported_source_refresh.mjs');
      const secret = backendSecret;
      // Backend-14: write-scoped gateway secret for claim/apply RPCs when
      // configured; read secret still verifies the soco refresh context.
      const writeSecret = env.PLAYBACK_BACKEND_WRITE_SECRET?.trim() || secret;
      const deadline=Date.now()+(ctx?.waitUntil?8000:800); // B3-49
      const budget=(cap)=>{const left=deadline-Date.now();if(left<=0)throw new Error("Refresh budget exhausted");return Math.min(cap,left);};
      const refreshPromise=refreshImportedSources(metadata,{
        rpc:async(name,fields)=>{
          const {data}=await fetchJsonWithTimeout(env.SUPABASE_URL.replace(/\/+$/,'')+'/rest/v1/rpc/'+name,
            {method:'POST',headers:{apikey:env.SUPABASE_PUBLISHABLE_KEY,'Content-Type':'application/json'},body:JSON.stringify({...fields,p_secret:writeSecret})},budget(1500));
          return data;
        },
        resolve:async(ref)=>{
          const {data}=await fetchJsonWithTimeout(env.SUPABASE_URL.replace(/\/+$/,'')+'/functions/v1/soco-links',
            {method:'POST',headers:{apikey:env.SUPABASE_PUBLISHABLE_KEY,'Content-Type':'application/json'},body:JSON.stringify({
              action:'streams',source:ref.source,refresh_match_id:matchId,refresh_link_id:ref.link_id,
              refresh_lease:ref.refresh_lease,refresh_secret:secret,skip_probe:true,preview_only:true,
            })},budget(4500));
          return data;
        },
      });
      if(ctx?.waitUntil){
        // B3-49: return current lines now; refreshed lines land on the
        // next stream-list request instead of delaying playback startup.
        ctx.waitUntil(refreshPromise.catch(()=>{}));
      } else {
        const renewed=await Promise.race([refreshPromise.catch(()=>false),
          new Promise(resolve=>setTimeout(()=>resolve(false),800))]);
        if(renewed)metadata=await loadStreamMetadata(env,matchId);
      }
    }
    if (!metadata.match_valid) {
      return json({ error: "Match not found." }, 404, {
        "Cache-Control": "no-store, max-age=0",
      });
    }
    const rawStreams = metadata.streams;
    const streams = await protectedClientLinks(rawStreams, env, publicOrigin, request);

    return json({
      ok: true,
      match_id: matchId,
      streams,
      blocked_streams: [],
      stream_count: streams.length,
      playable_stream_count: streams.length,
      blocked_stream_count: 0,
      // ClearKey lines configured by Admin are playable through the protected proxy.
      protected_playback: true,
      generated_at: new Date().toISOString(),
    }, 200, { "Cache-Control": "no-store, max-age=0" });
  } catch (_) {
    return json({ error: "Stream configuration upstream unavailable." }, 502, {
      "Cache-Control": "no-store, max-age=0",
    });
  }
}

async function loadChannelRows(env, {fresh = false} = {}) {
  // B3-11: single-flight shared by /channels and TV schedule.
  return coalesceViewerLookup(env, 'channel-rows:' + (fresh ? 'fresh' : 'cached'),
    () => loadChannelRowsOnce(env, {fresh}));
}
async function loadChannelRowsOnce(env, {fresh = false} = {}) {
  const base = env.SUPABASE_URL?.trim() || "";
  const key = env.SUPABASE_PUBLISHABLE_KEY?.trim() || "";
  if (!base || !key) throw new Error("Channel catalog is not configured.");
    const cache = globalThis.caches?.default;
    const cacheRequest = new Request('https://football-api.nyeinchanaung.us.ci/_channel-catalog/' + new URL(base).hostname);
    if (cache && !fresh) {
      try {
        const hit = await cache.match(cacheRequest);
        if (hit) {
          const rows = await hit.json();
          if (Array.isArray(rows)) return rows;
        }
      } catch (_) {}
    }
    const url = new URL(base.replace(/\/+$/, "") + "/rest/v1/channels");
    url.searchParams.set("select", "id,name,category,image_url,sort_order,epg_id,epg_source");
    url.searchParams.set("is_active", "eq.true");
    url.searchParams.set("order", "category.asc,sort_order.asc,name.asc,id.asc");
    url.searchParams.set("limit", "1000");
    const data = [];
    const deadline = Date.now() + 12000; // B3-11 total deadline
    for (let offset = 0; ; offset += 1000) {
      if (offset >= 10000) throw new Error("Channel catalog exceeds page budget.");
      const remaining = deadline - Date.now();
      if (remaining <= 0) {
        if (data.length) { data.truncated = true; break; } // B-20 partial, never cached below
        throw new Error("Channel catalog deadline exceeded.");
      }
      url.searchParams.set("offset", String(offset));
      const {data: page} = await fetchJsonWithTimeout(url, {
        headers: {apikey: key, Accept: "application/json"},
      }, Math.min(METADATA_TIMEOUT_MS, remaining));
      if (!Array.isArray(page)) throw new Error("Invalid channel catalog.");
      data.push(...page);
      if (page.length < 1000) break;
    }
    if (cache && !data.truncated) {
      await cache.put(cacheRequest, Response.json(data, {
        headers: {'Cache-Control': 'public, max-age=15, s-maxage=30, stale-while-revalidate=60'},
      })).catch(() => {});
    }
    return data;
}

async function handleChannels(env, request) {
  const fresh = await freshBypassAllowed(request, env, 'channels-catalog');
  // B3-09: completed cache hit before limiter, with 304 support.
  const cache = globalThis.caches?.default;
  const responseKey = new Request('https://football-api.nyeinchanaung.us.ci/_channels-response/' +
    new URL(env.SUPABASE_URL || 'https://unconfigured.invalid').hostname);
  if (cache && !fresh) {
    const hit = await cache.match(responseKey).catch(() => null);
    if (hit) {
      const etag = hit.headers.get('ETag');
      if (etag && ifNoneMatchHits(request, etag)) {
        hit.body?.cancel().catch(() => {}); // never await a tee-branch cancel
        return new Response(null, {status: 304, headers: hit.headers});
      }
      return hit;
    }
  }
  if (!(await allowRequest(request, env, 'channels-catalog', 90))) {
    return json({error: "Too many requests."}, 429, {"Retry-After": "60", "Cache-Control": "no-store"});
  }
  try {
    const channels = await loadChannelRows(env, {fresh});
    const response = await publicJson(request,
      {ok: true, channels, ...(channels.truncated ? {truncated: true} : {})},
      {"Cache-Control": (fresh || channels.truncated) ? 'no-store' : "public, max-age=15, s-maxage=30, stale-while-revalidate=60"});
    if (cache && !fresh && !channels.truncated && response.status === 200) {
      await cache.put(responseKey, response.clone()).catch(() => {});
    }
    return response;
  } catch (_) {
    return json({error: "Channel catalog is unavailable."}, 502);
  }
}

async function handleTvSchedule(request, env, incoming, ctx) {
  const fresh = await freshBypassAllowed(request, env, 'tv-schedule');
  const requestedDate = String(incoming.searchParams.get("date") || "");
  // B3-06: real calendar date within a bounded window; anything else
  // collapses to today so date variation cannot multiply guide fan-out.
  // B2-26: "today" is the Asia/Yangon civil date (UTC+6:30), matching
  // sanitizeTvSchedule's window start.
  const today = new Date(Date.now() + 6.5 * 3600000).toISOString().slice(0, 10);
  let date = today;
  if (/^\d{4}-\d{2}-\d{2}$/.test(requestedDate)) {
    const parsed = new Date(requestedDate + "T00:00:00Z");
    if (!Number.isNaN(parsed.getTime()) && parsed.toISOString().slice(0, 10) === requestedDate) {
      const offsetDays = Math.round((parsed - new Date(today + "T00:00:00Z")) / 86400000);
      if (offsetDays >= -2 && offsetDays <= 7) date = requestedDate;
    }
  }
  const requestedDays = Number(incoming.searchParams.get("days") || TV_GUIDE_MAX_DAYS);
  const days = [1, 3, 7, 8].includes(requestedDays) ? requestedDays : TV_GUIDE_MAX_DAYS;
  const guideFanoutAllowed = date >= today; // past dates: published/cached only

  try {
    const cache = globalThis.caches?.default;
    const responseUrl = new URL('https://football-api.nyeinchanaung.us.ci/_published-guide-response');
    responseUrl.search = new URLSearchParams({date, days:String(days)}).toString();
    const responseKey = new Request(responseUrl);
    if (cache && !fresh) {
      try {
        const hit = await cache.match(responseKey);
        if (hit?.headers.get('X-NCA-Cached-Guide') === '1' && hit.status === 200) {
          // Cache API may add the zone's browser TTL to stored responses.
          // Keep the public guide's short freshness bound on cache hits too.
          const headers = new Headers(hit.headers);
          headers.set('Cache-Control', 'public, max-age=30');
          headers.delete('Age');
          headers.delete('CF-Cache-Status');
          return new Response(hit.body, {status: 200, headers});
        }
      } catch (_) {}
    }
    // B-19: limiter only on cache miss, hits do not consume it.
    if (!(await allowRequest(request, env, "tv-schedule", 20))) {
      return json({ error: "Too many TV schedule requests. Try again shortly." }, 429, {
        "Retry-After": "60", "Cache-Control": "no-store",
      });
    }
    const cacheUrl = new URL('/_nca-public-epg-cache', request.url);
    cacheUrl.searchParams.set('date', date); cacheUrl.searchParams.set('days', String(days));
    const cacheRequest = new Request(cacheUrl);
    let cached = null;
    try { const hit = cache && await cache.match(cacheRequest); if (hit) cached = await hit.json(); } catch (_) {}
    // Reuse published programme metadata without invoking the paused Vercel
    // guide deployment. Saved identities are still checked against today's
    // catalog, including after a channel was deleted or rebound.
    const [catalog, publishedEpg] = await Promise.all([
      loadChannelRows(env, {fresh: fresh}).catch(() => null),
      loadPublishedChannelEpg(),
    ]);
    const withCatalog = guide => {
      if (catalog === null) return guide;
      const byId = new Map(guide.channels.map(row => [row.id, row]));
      return {...guide, channels: catalog.map(channel => {
        const savedGuide = byId.get(channel.id);
        const sameBinding = !savedGuide?.epg_id ||
          (savedGuide.epg_id === channel.epg_id && savedGuide.epg_source === channel.epg_source);
        return {...(sameBinding && savedGuide || {matchedEPG:false,programmes:[]}), ...channel};
      })};
    };
    if (publishedEpg && catalog !== null &&
        publishedEpg.channels.some(row => Array.isArray(row.programmes) && row.programmes.length)) {
      // B-19: an all-empty published guide falls through to fan-out.
      const byId = new Map(catalog.map(row => [row.id, row]));
      const verified = {...publishedEpg, channels: publishedEpg.channels.filter(row => {
        const saved = byId.get(row.id);
        const age = Date.now() - Date.parse(row.verified_at || publishedEpg.updated_at);
        return Number.isFinite(age) && age >= -600000 && age <= 18*3600000 &&
          (saved?.epg_source?.startsWith('GH:') || ['US2','UK1','CZ1','SK1','MY1','BR1','AU1','MX1'].includes(saved?.epg_source)) &&
          saved.epg_source === row.epg_source && saved.epg_id === row.epg_id;
      })};
      const baseline = withCatalog(sanitizeTvSchedule(cached || {}, date, days));
      const guide = withCatalog(sanitizeTvSchedule(mergeTvScheduleSources(baseline,
        [{source:'github-epg', ok:true, data:verified}]), date, days));
      if (!guide.channels.some(row => row.programmes?.length) &&
          catalog.length && guideFanoutAllowed) {
        // B-19 verified-empty: do not serve/cache an empty guide.
      } else {
      const response = await publicJson(request, guide, {'Cache-Control': fresh ? 'no-store' : 'public, max-age=30'});
      if (cache && response.status === 200 && !fresh) {
        const cachedResponse = response.clone();
        cachedResponse.headers.set('X-NCA-Cached-Guide', '1');
        const store = cache.put(responseKey, cachedResponse).catch(() => {});
        if (ctx?.waitUntil) ctx.waitUntil(store); else await store;
      }
      return response;
      }
    }
    if (cached && catalog !== null && !fresh) {
      return publicJson(request, withCatalog(sanitizeTvSchedule(cached, date, days)),
        {'Cache-Control': 'public, max-age=60'});
    }
    if (!guideFanoutAllowed && catalog !== null) {
      // B3-06: out-of-window dates never trigger Vercel guide fan-out.
      return publicJson(request, withCatalog(sanitizeTvSchedule(cached || {}, date, days)),
        {'Cache-Control': 'public, max-age=300'});
    }
    const upstream = new URL("/api/schedule", TV_GUIDE_ORIGIN);
    upstream.searchParams.set("date", date);
    upstream.searchParams.set("days", String(days));
    // Read the primary guide BEFORE launching optional region fan-out.
    // Cloudflare may limit concurrent connections to a single upstream host:
    // starting 18 optional lookups first previously starved this required
    // request and produced a 502 even though the primary guide was healthy.
    let data;
    try {
      ({data} = await fetchJsonWithTimeout(upstream,
        {headers: {Accept: "application/json"}, cf: {cacheTtl: 120, cacheEverything: true}}, METADATA_TIMEOUT_MS));
    } catch (error) {
      if (catalog === null) throw error;

      // The station catalogue remains usable while the programme origin is
      // unavailable. Only reuse cached programmes for an unchanged binding.
      const boundChannels = new Map(catalog.map(channel => [channel.id, channel]));
      const saved = sanitizeTvSchedule(cached, date, days);
      const bound = saved.channels.filter(row => {
        const channel = boundChannels.get(row.id);
        return row.epg_id && row.epg_source && channel?.epg_id === row.epg_id &&
          channel.epg_source === row.epg_source;
      });
      const guide = withCatalog({...saved, channels: bound});
      guide.matched_channels = bound.filter(row => row.matchedEPG && row.programmes.length).length;
      guide.updated_at = guide.matched_channels ? cached?.updated_at ?? null : null;
      guide.sources = [...(guide.matched_channels ? saved.sources : []),
        {name: "Programme guide", ok: false}];
      return publicJson(request, guide, {
        "Cache-Control": fresh ? "no-store" : "public, max-age=15, s-maxage=30, stale-while-revalidate=60",
      });
    }
    // Seed the guide with the current catalog before applying supplements.
    // A recently added station may not exist in the upstream catalog yet.
    const baseline = withCatalog(sanitizeTvSchedule(data, date, days));
    // The 18 optional regional feeds used to hold up every uncached guide
    // response for as long as 8.5 seconds. Give enrichment a short chance;
    // otherwise serve the verified baseline and finish the optional work in
    // the background. A cached regional result keeps coverage on warm loads.
    // Cache public programme metadata across isolates, never a request-owned
    // Promise. US2 is essential for NBC and must not wait behind 18 slow feeds.
    const enrichment = loadExtendedTvGuide(date, days);
    await Promise.all([
      Promise.race([enrichment.settled, new Promise(resolve => setTimeout(resolve, cached ? 100 : 1100))]),
      cached ? Promise.resolve() : Promise.race([Promise.all([
        enrichment.essential,
        enrichment.canadian,
      ]), new Promise(resolve => setTimeout(resolve, 2600))]),
    ]);
    const supplements = [
      ...(cached ? [{source:'cached-regional',ok:true,data:withCatalog(cached)}] : []),
      ...enrichment.snapshot(),
    ];
    const schedule = withCatalog(sanitizeTvSchedule(mergeTvScheduleSources(baseline, supplements), date, days));
    const complete = Promise.all([
      enrichment.settled,
      cached ? fetchJsonWithTimeout(upstream, {headers:{Accept:'application/json'}}, METADATA_TIMEOUT_MS)
        .then(result => withCatalog(sanitizeTvSchedule(result.data,date,days))).catch(() => baseline)
        : Promise.resolve(baseline),
    ]).then(async ([results, freshBaseline]) => {
      if (cache && results.some(result => result.ok && result.data.channels.some(channel => channel.matchedEPG && channel.programmes?.length))) {
        // GitHub rows are checked against the current binding on every read;
        // do not put those rows in the independent regional metadata cache.
        const full = withCatalog(sanitizeTvSchedule(mergeTvScheduleSources(freshBaseline, results), date, days));
        await cache.put(cacheRequest, Response.json(full, {headers:{'Cache-Control':'public, max-age=180'}}));
      }
    }).catch(() => {});
    if (ctx?.waitUntil) ctx.waitUntil(complete); else await complete;
    return publicJson(request, schedule, {
      // A baseline-only response gets a short TTL so regional enrichment can
      // appear on the next request; full guides stay cacheable for 2 minutes.
      "Cache-Control": fresh ? 'no-store' : schedule.channels.some(channel => channel.name === 'NBC' && channel.matchedEPG) || cached
        ? "public, max-age=120" : "public, max-age=10",
    });
  } catch (_) {
    return json({ error: "TV schedule is temporarily unavailable." }, 502, {
      "Cache-Control": "no-store",
    });
  }
}

async function loadPublishedChannelEpg() {
  try {
    const {data} = await fetchJsonWithTimeout(
      'https://raw.githubusercontent.com/nyeinchanaung75299-eng/football-stream-app/feed/public/channel-epg.json',
      {headers:{Accept:'application/json'}, cf:{cacheTtl:300, cacheEverything:true}}, 3000,
    );
    const age = Date.now() - Date.parse(data?.updated_at || '');
    if (data?.ok !== true || !Array.isArray(data.channels) || !data.channels.length || !Number.isFinite(age) || age < -600000 || age > 18*3600000) return null;
    return data;
  } catch (_) { return null; }
}

// Every route is fixed and owned by the user's public match-guide deployment.
// No arbitrary client URL is accepted, and partial provider outages simply
// leave their rows unmatched. Limit enrichment time so Vercel-first remains
// usable on slow Myanmar mobile networks.
const EXTENDED_TV_GUIDES = [
  ...["UK1", "US2", "CZ1", "AU1", "SK1", "MY1"]
    .map((source) => ({ path: "/api/epg-match", source })),
  ...["IC_BR", "IC_CA", "IC_UY", "IC_ID", "IC_PH", "IC_DE", "IC_TH", "IC_US"]
    .map((source) => ({ path: "/api/epg-country", source })),
  { path: "/api/epg-mx", source: "MX1" },
  { path: "/api/epg-ca", source: "CA1" },
  { path: "/api/regional", source: "regional" },
  { path: "/api/uk-extended", source: "uk-extended" },
];
const EXTENDED_GUIDE_CACHE = new Map();
function loadExtendedTvGuide(date, days) {
  // B2-03: one fan-out per date/days per isolate per 5 minutes, shared by
  // every concurrent viewer. The 18 Vercel guide calls must not repeat
  // per uncached/fresh request.
  const cacheKey = date + ':' + days;
  const existing = EXTENDED_GUIDE_CACHE.get(cacheKey);
  if (existing && existing.until > Date.now()) return existing.handle;
  const completed = new Array(EXTENDED_TV_GUIDES.length);
  const jobs = EXTENDED_TV_GUIDES.map(async ({ path, source }, index) => {
    const url = new URL(path, TV_GUIDE_ORIGIN);
    url.searchParams.set("date", date);
    url.searchParams.set("days", String(days));
    if (path === "/api/epg-match" || path === "/api/epg-country") {
      url.searchParams.set("source", source);
    }
    try {
      const { data } = await fetchJsonWithTimeout(url, {
        headers: { Accept: "application/json" },
        cf: { cacheTtl: 300, cacheEverything: true },
      }, 8500);
      if (!Array.isArray(data?.channels)) throw Error("Guide had no channels");
      return completed[index] = { source, data, ok: true };
    } catch (_) {
      return completed[index] = { source, data: null, ok: false };
    }
  });
  const handle = {
    settled: Promise.all(jobs),
    essential: jobs[EXTENDED_TV_GUIDES.findIndex(row => row.source === 'US2')],
    // TSN and other Canadian channels must get an early guide chance too.
    canadian: jobs[EXTENDED_TV_GUIDES.findIndex(row => row.source === 'IC_CA')],
    snapshot: () => completed.filter(Boolean),
  };
  if (EXTENDED_GUIDE_CACHE.size > 32) {
    for (const [key, value] of EXTENDED_GUIDE_CACHE) {
      if (value.until <= Date.now()) EXTENDED_GUIDE_CACHE.delete(key);
    }
    while (EXTENDED_GUIDE_CACHE.size > 32) EXTENDED_GUIDE_CACHE.delete(EXTENDED_GUIDE_CACHE.keys().next().value);
  }
  const entry = { until: Date.now() + 5 * 60000, handle };
  EXTENDED_GUIDE_CACHE.set(cacheKey, entry);
  // B3-51: all-failed enrichment retries after 60s, not 5 minutes.
  handle.settled.then((results) => {
    if (!results.some((r) => r.ok)) entry.until = Math.min(entry.until, Date.now() + 60000);
  }).catch(() => {});
  return handle;
}

function mergeTvScheduleSources(base, supplements) {
  const safeBase = base && typeof base === "object" ? base : {};
  const existing = Array.isArray(safeBase.channels) ? safeBase.channels : [];
  const rows = existing.map((channel) => ({
    ...channel,
    programmes: Array.isArray(channel.programmes) ? [...channel.programmes] : [],
  }));
  const byId = new Map(rows.map((channel) => [String(channel.id), channel]));
  const sourceRows = Array.isArray(safeBase.sources) ? [...safeBase.sources] : [];
  for (const supplement of supplements) {
    const { source, data, ok } = supplement;
    // A regional API can report several distinct EPG feed health statuses.
    if (ok && Array.isArray(data?.sources) && data.sources.length) {
      for (const feed of data.sources) {
        sourceRows.push({
          name: source === "regional"
            ? `regional:${String(feed.name || "unknown")}` : source,
          ok: feed.ok === true,
        });
      }
    } else if (source !== "uk-extended") {
      sourceRows.push({ name: source, ok: false });
    }
    if (!ok) continue;
    for (const found of data.channels) {
      const channel = byId.get(String(found?.id || ""));
      if (!channel || found?.matchedEPG !== true) continue;
      const programmes = Array.isArray(found.programmes)
        ? found.programmes.filter((p) => p && Number(p.start) > 0)
        : [];
      if (!programmes.length) continue;
      channel.matchedEPG = true;
      if (!channel.region) channel.region = found.region;
      if (!channel.guide_candidate) channel.guide_candidate = found.guide_candidate === true;
      channel.programmes.push(...programmes);
    }
  }
  for (const channel of rows) {
    const unique = new Map();
    for (const programme of channel.programmes) {
      const key = `${programme.start}:${programme.title || ""}:${programme.subtitle || ""}`;
      if (!unique.has(key)) unique.set(key, programme);
    }
    channel.programmes = [...unique.values()]
      .sort((a, b) => Number(a.start) - Number(b.start))
      .slice(0, 200);
  }
  const sourcesByName = new Map();
  for (const row of sourceRows) {
    const previous = sourcesByName.get(row.name);
    sourcesByName.set(row.name, {...row, ok: previous?.ok === true || row.ok === true});
  }
  return { ...safeBase, sources: [...sourcesByName.values()], channels: rows };
}

function sanitizeTvSchedule(raw, date, days) {
  const source = raw && typeof raw === "object" ? raw : {};
  const text = (value, limit = 240) =>
    typeof value === "string" ? value.trim().slice(0, limit) : "";
  const timestamp = (value) => {
    const number = Number(value);
    if (!Number.isFinite(number) || number <= 0) return null;
    // Providers send epoch ms; window math is epoch seconds (B3-51).
    return Math.floor(number > 1e12 ? number / 1000 : number);
  };
  const windowStart = Date.parse(date + "T00:00:00+06:30") / 1000;
  const windowEnd = windowStart + days * 86400;
  const programmes = (rows) => Array.isArray(rows) ? rows
    .filter((row) => { const start = timestamp(row?.start);
      return start != null && start >= windowStart - 86400 && start < windowEnd; })
    .sort((a, b) => Number(a.start) - Number(b.start)).slice(0, 200)
    .map((row) => {
      const start = timestamp(row?.start);
      if (start == null) return null;
      return {
        start: Math.floor(Number(row.start)), // preserve provider unit (ms)
        end: row?.end == null ? null : Math.floor(Number(row.end)),
        title: text(row?.title),
        subtitle: text(row?.subtitle, 260),
        description: text(row?.description, 360),
        // Public EPG confidence flags, never credentials or video URLs.
        stream_ambiguous: row?.stream_ambiguous === true,
        stream_confirmed: row?.stream_confirmed === true,
      };
    })
    .filter(Boolean) : [];

  return {
    ok: true,
    date,
    days,
    timezone: text(source.timezone, 80) || "Asia/Yangon",
    updated_at: text(source.updated_at, 80) || new Date().toISOString(),
    sources: Array.isArray(source.sources) ? source.sources.slice(0, 32)
      .map((row) => ({ name: text(row?.name, 80), ok: row?.ok === true }))
      .filter((row) => row.name) : [],
    matched_channels: Array.isArray(source.channels)
      ? source.channels.filter((c) => c?.matchedEPG === true && c?.programmes?.length).length : 0,
    channels: Array.isArray(source.channels) ? source.channels.slice(0, 10000)
      .map((row) => ({
        id: text(row?.id, 100),
        name: text(row?.name),
        image_url: /^https:\/\/[^\s]{1,2000}$/.test(text(row?.image_url, 2000)) ? text(row?.image_url, 2000) : "", 
        category: text(row?.category, 100),
        matchedEPG: row?.matchedEPG === true,
        guide_candidate: row?.guide_candidate === true,
        region: text(row?.region, 40),
        // Keep the saved EPG binding separate from programme availability.
        // Admin must distinguish "linked, guide pending" from "not linked".
        epg_id: text(row?.epg_id, 240),
        epg_source: text(row?.epg_source, 100),
        programmes: programmes(row?.programmes),
      }))
      .filter((row) => row.id && row.name) : [],
  };
}

async function handleChannelStreams(request, channelId, env, publicOrigin) {
  const base = env.SUPABASE_URL?.trim() || "";
  const key = env.SUPABASE_PUBLISHABLE_KEY?.trim() || "";
  const secret = env.PLAYBACK_BACKEND_SECRET?.trim() || "";
  if (!base || !key || !secret) {
    return json({error: "Channel playback is not configured."}, 503);
  }
  if (!(await allowRequest(request, env, "stream-list", 30))) {
    return json({error: "Too many stream requests."}, 429,
      {"Retry-After": "60", "Cache-Control": "no-store"});
  }
  try {
    const {data} = await fetchJsonWithTimeout(
      base.replace(/\/+$/, "") + "/rest/v1/rpc/get_channel_metadata_for_gateway",
      {method: "POST", headers: {
        apikey: key, Accept: "application/json", "Content-Type": "application/json",
      }, body: JSON.stringify({p_channel_id: channelId, p_secret: secret})},
      METADATA_TIMEOUT_MS,
    );
    if (typeof data?.channel_valid !== "boolean" || !Array.isArray(data.streams)) {
      throw new Error("Invalid channel metadata.");
    }
    if (!data.channel_valid) return json({error: "Channel not found."}, 404);
    const streams = await protectedClientLinks(data.streams, env, publicOrigin, request);
    return json({ok: true, channel_id: channelId, streams,
      stream_count: streams.length}, 200, {"Cache-Control": "no-store"});
  } catch (_) {
    return json({error: "Channel lines are unavailable."}, 502,
      {"Cache-Control": "no-store"});
  }
}

async function combatGateway(env, id) {
  const base = env.SUPABASE_URL.trim().replace(/\/+$/, "");
  const {data} = await fetchJsonWithTimeout(base + "/rest/v1/rpc/get_viewer_combat_for_gateway", {
    method: "POST",
    headers: {apikey: env.SUPABASE_PUBLISHABLE_KEY, "Content-Type": "application/json"},
    body: JSON.stringify({p_id: id, p_secret: env.PLAYBACK_BACKEND_SECRET.trim()}),
  }, id ? METADATA_TIMEOUT_MS : 1600);
  return data;
}

let combatScheduleCache = null; // B3-55
async function loadCombatSchedule(env) {
  if (!env.SUPABASE_URL || !env.SUPABASE_PUBLISHABLE_KEY || !env.PLAYBACK_BACKEND_SECRET) return [];
  const cached = combatScheduleCache;
  if (cached?.until > Date.now()) return cached.rows;
  // B-8: negative-cache failures 45s; serve stale rows up to 10 minutes.
  if (cached?.failUntil > Date.now())
    return cached.fetchedAt > Date.now() - 600000 ? cached.rows : [];
  return coalesceViewerLookup(env, 'combat-schedule', async () => {
    try {
      const {matches} = await combatGateway(env, null);
      if (!Array.isArray(matches)) throw Error('Invalid combat schedule');
      combatScheduleCache = {rows: matches, fetchedAt: Date.now(),
        until: Date.now() + 30000, failUntil: 0};
      return matches;
    } catch {
      const stale = combatScheduleCache;
      combatScheduleCache = {rows: stale?.rows || [],
        fetchedAt: stale?.fetchedAt || 0, until: 0,
        failUntil: Date.now() + 45000};
      return stale?.fetchedAt > Date.now() - 600000 ? stale.rows : [];
    }
  });
}

async function loadStreamMetadata(env, matchId) {
  if (/^[0-9a-f]{28}$/.test(matchId)) return combatGateway(env, matchId);
  const base = env.SUPABASE_URL.trim().replace(/\/+$/, "");
  const headers = {
    apikey: env.SUPABASE_PUBLISHABLE_KEY.trim(), Accept: "application/json",
    "Content-Type": "application/json",
  };
  const body = JSON.stringify({
    p_match_id: matchId, p_secret: env.PLAYBACK_BACKEND_SECRET.trim(),
  });
  try {
    const { data } = await fetchJsonWithTimeout(
      base + "/rest/v1/rpc/get_stream_metadata_for_gateway",
      { method: "POST", headers, body }, METADATA_TIMEOUT_MS,
    );
    if (typeof data?.match_valid !== "boolean" || !Array.isArray(data.streams)) {
      throw new Error("Invalid gateway metadata response.");
    }
    return data;
  } catch (error) {
    // An older database can continue serving during the Worker/RPC rollout.
    // Other HTTP failures and timeouts must not trigger duplicate DB work.
    if (error.status !== 404) throw error;
  }

  const matchUrl = new URL(base + "/rest/v1/matches");
  matchUrl.searchParams.set("select", "id");
  matchUrl.searchParams.set("id", "eq." + matchId);
  matchUrl.searchParams.set("is_active", "eq.true");
  matchUrl.searchParams.set("publish_state", "eq.published");
  matchUrl.searchParams.set("is_featured", "eq.true");
  matchUrl.searchParams.set("limit", "1");
  const { data: matches } = await fetchJsonWithTimeout(
    matchUrl, { headers }, METADATA_TIMEOUT_MS,
  );
  if (!Array.isArray(matches)) throw new Error("Invalid match response.");
  if (!matches.length) return { match_valid: false, streams: [] };
  const { data: streams } = await fetchJsonWithTimeout(
    base + "/rest/v1/rpc/get_stream_links_for_gateway",
    { method: "POST", headers, body }, METADATA_TIMEOUT_MS,
  );
  if (!Array.isArray(streams)) throw new Error("Invalid stream response.");
  return { match_valid: true, streams };
}

async function loadMatchRows(env) {
  return coalesceViewerLookup(env, 'published-matches', () => loadMatchRowsOnce(env));
}

async function loadMatchRowsOnce(env) {
  const base = env.SUPABASE_URL?.trim() || "";
  const key = env.SUPABASE_PUBLISHABLE_KEY?.trim() || "";

  if (base && key) {
    try {
      const headers = { apikey: key, Accept: "application/json" };
      const matchesUrl = new URL(base.replace(/\/+$/, "") + "/rest/v1/matches");
      matchesUrl.searchParams.set("select", MATCH_FIELDS.join(","));
      matchesUrl.searchParams.set("is_active", "eq.true");
      matchesUrl.searchParams.set("publish_state", "eq.published");
      matchesUrl.searchParams.set("is_featured", "eq.true");
      matchesUrl.searchParams.set("order", "kickoff_at.asc,sort_order.asc");
      // B3-10: kickoff window + one extra row as truncation signal.
      // Live rows always stay (owner instruction on stale live match).
      matchesUrl.searchParams.set("or", "(is_live.eq.true,and(kickoff_at.gte." +
        new Date(Date.now() - 12 * 3600000).toISOString() + ",kickoff_at.lte." +
        new Date(Date.now() + 7 * 86400000).toISOString() + "))");
      matchesUrl.searchParams.set("limit", "501");
      const matchResult = await Promise.allSettled([
        fetchJsonWithTimeout(matchesUrl, { headers }),
      ]).then(([r]) => r);
      let countResult = { status: "fulfilled", value: { data: [] } };
      if (matchResult.status === "fulfilled" && Array.isArray(matchResult.value.data) &&
          matchResult.value.data.length) {
        // Counts only for returned matches, chunked (no 2,000-row scan
        // that silently zeroes later matches).
        const ids = matchResult.value.data.slice(0, 500).map((row) => String(row.id)).filter(Boolean);
        const chunks = [];
        for (let i = 0; i < ids.length; i += 100) chunks.push(ids.slice(i, i + 100));
        const settled = await Promise.allSettled(chunks.map((chunk) => {
          const countsUrl = new URL(base.replace(/\/+$/, "") + "/rest/v1/match_stream_counts");
          countsUrl.searchParams.set("select", "match_id,stream_count");
          countsUrl.searchParams.set("match_id", "in.(" + chunk.join(",") + ")");
          countsUrl.searchParams.set("limit", "100");
          return fetchJsonWithTimeout(countsUrl, { headers });
        }));
        countResult = settled.every((r) => r.status === "fulfilled")
          ? { status: "fulfilled", value: { data: settled.flatMap((r) => r.value.data || []) } }
          : { status: "rejected" };
      }
      if (matchResult.status === "fulfilled") {
        const matches = matchResult.value.data;
        if (Array.isArray(matches)) {
          // No matches remains authoritative even if counts are unavailable.
          if (matches.length === 0) return { source: "supabase", rows: [] };
          if (countResult.status !== "fulfilled" ||
              !Array.isArray(countResult.value.data)) {
            throw new Error("Match availability counts are unavailable.");
          }
          const counts = countResult.value.data;
          const byMatch = new Map();
          if (Array.isArray(counts)) {
            for (const raw of counts) {
              const matchId = String(raw.match_id || "");
              if (!matchId) continue;
              byMatch.set(
                matchId,
                Math.max(0, Number(raw.stream_count || 0)),
              );
            }
          }
          return {
            source: "supabase",
            truncated: matches.length > 500,
            rows: matches.slice(0, 500).map((raw) => ({
              ...raw,
              stream_count: byMatch.get(String(raw.id || "")) || 0,
            })),
          };
        }
      }
    } catch (_) {}
  }

  // B3-54: negative-cache mirror failures briefly; edge-cache the mirror.
  const mirrorFailure = completedCacheGet("matches-mirror-failure");
  if (mirrorFailure) throw new Error("Mirror recently unavailable.");
  const mirror = env.GITHUB_MIRROR_URL?.trim() || DEFAULT_MIRROR;
  let rows;
  try {
    ({ data: rows } = await fetchJsonWithTimeout(mirror, {
      headers: { Accept: "application/json" },
      cf: { cacheTtl: 60, cacheEverything: true },
    }));
  } catch (error) {
    completedCacheSet("matches-mirror-failure", true, 20000);
    throw error;
  }
  const mirrorRows = Array.isArray(rows) ? rows
    : Array.isArray(rows?.matches) ? rows.matches : null;
  if (!mirrorRows) throw new Error("Invalid mirror response.");
  // B-9: bare-list mirrors carry no updated_at; infer freshness from
  // the newest row updated_at so a stalled sync is visible, not silent.
  let mirrorUpdated = rows?.updated_at ? Date.parse(rows.updated_at) : NaN;
  if (!Number.isFinite(mirrorUpdated)) {
    for (const row of mirrorRows) {
      const t = Date.parse(row?.updated_at || '');
      if (Number.isFinite(t) && (!Number.isFinite(mirrorUpdated) || t > mirrorUpdated))
        mirrorUpdated = t;
    }
  }
  const mirrorAge = Number.isFinite(mirrorUpdated) ? Date.now() - mirrorUpdated : NaN;
  const mirrorStale = !Number.isFinite(mirrorAge) || mirrorAge > 6 * 3600000;
  if (mirrorStale) {
    console.warn(JSON.stringify({ event: "matches_mirror_stale",
      age_ms: Number.isFinite(mirrorAge) ? mirrorAge : null }));
  }
  return { rows: mirrorRows, source: "github", stale: mirrorStale };
}

// Keep JSON metadata deadlines active through response-body parsing, rather
// than only until headers arrive. Media segment streaming uses its own path.
async function fetchJsonWithTimeout(url, options = {}, timeoutMs = 4000) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  try {
    const response = await fetch(url, { ...options, signal: controller.signal });
    if (!response.ok) {
      const error = new Error("Backend returned HTTP " + response.status);
      error.status = response.status;
      controller.abort();
      throw error;
    }
    return {
      status: response.status,
      data: JSON.parse(await readBoundedText(response, MAX_METADATA_BYTES)),
    };
  } finally {
    clearTimeout(timer);
  }
}

async function readBoundedBytes(response, maxBytes, signal) {
  const reader = response.body?.getReader();
  if (!reader) return new Uint8Array();
  const chunks = []; let total = 0;
  const cancel = () => { void reader.cancel().catch(() => {}); };
  signal?.addEventListener("abort", cancel, { once: true });
  try {
    for (;;) {
      signal?.throwIfAborted();
      const { done, value } = await reader.read();
      signal?.throwIfAborted();
      if (done) break;
      total += value.byteLength;
      if (total > maxBytes) throw new RangeError("Body too large.");
      chunks.push(value);
    }
  } finally {
    signal?.removeEventListener("abort", cancel);
    cancel();
  }
  const bytes = new Uint8Array(total); let offset = 0;
  for (const chunk of chunks) { bytes.set(chunk, offset); offset += chunk.length; }
  return bytes;
}

// Only bounded metadata/manifest bodies are buffered. Media is streamed.
async function readBoundedText(response, maxBytes, signal) {
  const reader = response.body?.getReader();
  if (!reader) return "";
  const cancel = () => { void reader.cancel().catch(() => {}); };
  signal?.addEventListener("abort", cancel, { once: true });
  const decoder = new TextDecoder();
  let text = "";
  let total = 0;
  try {
    for (;;) {
      signal?.throwIfAborted();
      const { done, value } = await reader.read();
      signal?.throwIfAborted();
      if (done) break;
      total += value.byteLength;
      if (total > maxBytes) throw new RangeError("Metadata response too large.");
      text += decoder.decode(value, { stream: true });
    }
    return text + decoder.decode();
  } finally {
    signal?.removeEventListener("abort", cancel);
    cancel();
  }
}

function sanitizeMatchMetadata(raw) {
  const source = { ...raw };
  const links = Array.isArray(source.stream_links) ? source.stream_links : [];
  const result = {};
  for (const field of MATCH_FIELDS) result[field] = source[field];
  if (source.source === 'combat') {
    result.event_title = source.event_title || null;
    result.source_civil_date = source.source_civil_date || null;
  }
  const status = String(result.status_short || "").trim().toUpperCase();
  if (result.is_finished || /^(?:FT|AET|PEN|FINISHED|ENDED|FULL TIME|COMPLETED|AWD|WO|CANC|ABD)$/.test(status)) {
    result.is_live = false;
  }
  const embeddedCount = advertisedLinkCount(links);
  const authoritativeCount = advertisedLinkCount(source.stream_count);
  result.stream_count = Math.max(embeddedCount, authoritativeCount);
  result.public_stream_count = 0;
  return result;
}

function advertisedLinkCount(raw) {
  if (typeof raw === "number" && Number.isFinite(raw)) {
    return Math.max(0, Math.floor(raw));
  }
  const links = Array.isArray(raw) ? raw : [];
  const now = Date.now();
  return links.filter((link) => {
    if (link.is_active !== true) return false;
    const availableFrom = Date.parse(String(link.available_from || ""));
    if (Number.isFinite(availableFrom) && now < availableFrom) return false;
    const expiresAt = Date.parse(String(link.expires_at || ""));
    if (Number.isFinite(expiresAt) && now >= expiresAt) return false;
    if (link.use_webview === true) return false;
    const streamUrl = String(link.stream_url || "").trim();
    return streamUrl.length > 0;
  }).length;
}

// B3-19: bind a playback session to the minting client's network
// (IPv4 /24, IPv6 /64, hashed). Enforcement is soft by default because
// Myanmar carrier IPs rotate: a mismatched network gets a much smaller
// distinct-IP budget instead of a hard failure, and
// PLAYBACK_BIND_IP=1 turns mismatch into a hard 403 once the operator
// has confirmed mint/playback networks match in production logs.
// Device binding is not possible for old APKs: players fetch /p/<token>
// with no installation header, so the network is the strongest signal
// that does not break them. v2 hashes are HMACs keyed by the playback
// secret (the v1 unsalted SHA-256 of a /24 was brute-forceable back to
// the network); verification still accepts v1 hashes so sessions minted
// before this deploy (max 2h) keep matching under the hard bind too.
function playbackNetwork(ip) {
  const value = String(ip || '').trim().toLowerCase().split('%')[0];
  const ipv4 = value.match(/^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/);
  if (ipv4) {
    const octets = ipv4.slice(1).map(Number);
    if (octets.some((octet) => octet > 255)) return '';
    return octets.slice(0, 3).join('.') + '.0/24';
  }
  if (!value.includes(':')) return '';
  // Expand compressed IPv6 properly: the old split(':').slice(0,4)
  // kept host bits for addresses like 2001:db8::1, so the same /64
  // hashed differently per host and false-mismatched.
  let text = value;
  const embedded = text.match(/^(.*:)(\d{1,3}(?:\.\d{1,3}){3})$/);
  if (embedded) {
    const octets = embedded[2].split('.').map(Number);
    if (octets.some((octet) => octet > 255)) return '';
    const hi = ((octets[0] << 8) | octets[1]).toString(16);
    const lo = ((octets[2] << 8) | octets[3]).toString(16);
    text = embedded[1] + hi + ':' + lo;
  }
  const halves = text.split('::');
  if (halves.length > 2) return '';
  const head = halves[0] ? halves[0].split(':') : [];
  const tail = halves.length === 2 && halves[1] ? halves[1].split(':') : [];
  if (halves.length === 1 && head.length !== 8) return '';
  if (head.length + tail.length > 8) return '';
  const groups = [...head,
    ...Array(8 - head.length - tail.length).fill('0'), ...tail];
  if (groups.some((group) => !/^[0-9a-f]{1,4}$/.test(group))) return '';
  const words = groups.map((group) => parseInt(group, 16));
  // IPv4-mapped ::ffff:a.b.c.d binds as the IPv4 /24 it really is, so
  // a mint on the mapped form matches playback on the plain form.
  if (words.slice(0, 5).every((word) => word === 0) && words[5] === 0xffff)
    return [words[6] >> 8, words[6] & 255, words[7] >> 8].join('.') + '.0/24';
  return words.slice(0, 4)
    .map((word) => word.toString(16).padStart(4, '0')).join(':') + '::/64';
}
async function playbackClientIp(request, env) {
  return await signedRelayClientIp(request, env) ||
    request.headers.get('CF-Connecting-IP') || '';
}
async function playbackNetworkHash(request, env) {
  if (!request) return null;
  const network = playbackNetwork(await playbackClientIp(request, env));
  const secret = env?.PLAYBACK_SESSION_SECRET?.trim() ||
    env?.PLAYBACK_BACKEND_SECRET?.trim() || '';
  if (!network || !secret) return null;
  const key = await crypto.subtle.importKey('raw',
    new TextEncoder().encode(secret), { name: 'HMAC', hash: 'SHA-256' },
    false, ['sign']);
  const mac = await crypto.subtle.sign('HMAC', key,
    new TextEncoder().encode('playback-network-v2:' + network));
  return bytesToBase64Url(new Uint8Array(mac)).slice(0, 22);
}
async function playbackNetworkMatches(request, env, expected) {
  const ip = await playbackClientIp(request, env);
  const candidates = [];
  const network = playbackNetwork(ip);
  if (network) {
    const secrets = [...new Set([
      env?.PLAYBACK_SESSION_SECRET?.trim(),
      env?.PLAYBACK_BACKEND_SECRET?.trim(),
    ].filter(Boolean))];
    for (const secret of secrets) {
      const key = await crypto.subtle.importKey('raw',
        new TextEncoder().encode(secret), { name: 'HMAC', hash: 'SHA-256' },
        false, ['sign']);
      const mac = await crypto.subtle.sign('HMAC', key,
        new TextEncoder().encode('playback-network-v2:' + network));
      candidates.push(bytesToBase64Url(new Uint8Array(mac)).slice(0, 22));
    }
  }
  // Legacy v1 candidate, byte-for-byte the pre-v2 algorithm, only so
  // in-flight sessions still match; new sessions never mint it.
  const legacyNetworks = new Set();
  if (/^\d{1,3}(\.\d{1,3}){3}$/.test(ip))
    legacyNetworks.add(ip.split('.').slice(0, 3).join('.') + '.0/24');
  else if (ip.includes(':')) {
    // Pre-expansion v1 form (raw slice) for sessions minted before the
    // :: expansion fix, plus the expanded form main minted after it.
    legacyNetworks.add(ip.toLowerCase().split(':').slice(0, 4).join(':') + '::/64');
    const mapped = ip.toLowerCase().match(/::ffff:(\d{1,3}(?:\.\d{1,3}){3})$/);
    if (mapped) legacyNetworks.add(mapped[1].split('.').slice(0, 3).join('.') + '.0/24');
    else if (network) {
      // network is the padded /64; the expanded v1 form is unpadded.
      legacyNetworks.add(network.replace('::/64', '').split(':')
        .map((x) => parseInt(x, 16).toString(16)).join(':') + '::/64');
    }
  }
  for (const legacyNetwork of legacyNetworks) {
    const digest = await crypto.subtle.digest('SHA-256',
      new TextEncoder().encode('playback-network-v1:' + legacyNetwork));
    candidates.push(bytesToBase64Url(new Uint8Array(digest)).slice(0, 22));
  }
  if (!candidates.length) return null; // unknown network: no verdict
  return candidates.includes(expected);
}
async function protectedClientLinks(raw, env, publicOrigin, request = null) {
  const networkHash = await playbackNetworkHash(request, env);
  const backendSecret = env.PLAYBACK_BACKEND_SECRET?.trim() || "";
  if (!backendSecret) return [];

  const links = Array.isArray(raw) ? raw : [];
  const now = Date.now();
  const nowSeconds = Math.floor(now / 1000);
  // 2h cap (was 3h): long enough for a full match without a list refresh,
  // short enough to bound a leaked bearer session. See Backend-5 note.
  // B2-14: operator may shorten via PLAYBACK_SESSION_TTL_SECONDS
  // (clamped 30m-2h) once player manifest-refresh is verified; default
  // unchanged so old APKs are not cut mid-match.
  const configuredTtl = Number(env.PLAYBACK_SESSION_TTL_SECONDS);
  const maxLifetime = Number.isFinite(configuredTtl) && configuredTtl > 0
    ? Math.min(2 * 60 * 60, Math.max(30 * 60, Math.floor(configuredTtl)))
    : 2 * 60 * 60;
  // B2-33: cap the list and encrypt with bounded parallelism so a huge
  // line list cannot slow the stream-list response unboundedly.
  const candidates = [...links].sort(compareLinks).slice(0, 300);
  const processLink = async (link) => {
    if (link.is_active !== true || link.use_webview === true) return null;
    const availableFrom = Date.parse(String(link.available_from || ""));
    if (Number.isFinite(availableFrom) && now < availableFrom) return null;
    const expiresAt = Date.parse(String(link.expires_at || ""));
    if (Number.isFinite(expiresAt) && now >= expiresAt) return null;
    if (Number.isFinite(expiresAt) && expiresAt - now <= 30000) return null;

    const upstreamUrl = String(link.stream_url || "").trim();
    if (!upstreamUrl || upstreamUrl.length > 4096) return null; // B-15
    if (String(link.referer || "").trim().length > 2048 ||
        String(link.origin || "").trim().length > 2048) return null;
    try { publicMediaTarget(upstreamUrl); } catch { return null; } // B3-53 validate at generation

    const keyId = String(link.key_id || "").trim();
    const keyData = String(link.key_data || "").trim();
    // A ClearKey source is playable only when Admin supplied the complete
    // Key ID + Key Data pair. Incomplete key configuration is skipped.
    if ((keyId && !keyData) || (!keyId && keyData)) return null;

    const declaredRaw = String(link.stream_type || "auto").toLowerCase();
    const declaredType = ["hls", "m3u8", "dash", "mpd", "mp4", "flv", "auto"].includes(declaredRaw)
      ? declaredRaw : "auto"; // B3-53 allowlist
    const streamType =
      declaredType === "mpd"
        ? "dash"
        : declaredType === "m3u8"
          ? "hls"
          : declaredType;

    const sourceTtl = Number.isFinite(expiresAt)
      ? Math.floor((expiresAt - now) / 1000)
      : maxLifetime;
    if (sourceTtl <= 0) return null;
    const maxTtl = Math.min(maxLifetime, sourceTtl);
    const sessionKey = crypto.getRandomValues(new Uint8Array(32));
    const session = {
      u: upstreamUrl,
      r: String(link.referer || "").trim(),
      o: String(link.origin || "").trim(),
      t: streamType,
      k: bytesToBase64Url(sessionKey),
      e: nowSeconds + maxTtl,
      ...(networkHash ? { n: networkHash } : {}),
      // ClearKey pair travels only inside this encrypted, expiring session
      // and is served by /p/<token>/clearkey, never in list responses.
      ...(keyId && keyData ? { kid: keyId, key: keyData } : {}),
    };

    // Stateless encrypted session: every playback request can validate and
    // decrypt the token locally, so HLS/DASH segment requests no longer read
    // or write Workers KV.
    const sessionToken = await encryptPlaybackSession(session,
      playbackSessionSecret(env, backendSecret));
    if (sessionToken.length > 8192) { // B-15 never mint a token playback rejects
      console.warn(JSON.stringify({event: 'playback_session_too_long'}));
      return null;
    }

    return {
      id: link.id,
      label: link.label,
      resolution: link.resolution,
      stream_type: link.stream_type,
      stream_url: publicOrigin.replace(/\/+$/, "") + "/p/" + sessionToken,
      referer: null,
      origin: null,
      // The upstream URL and ClearKey value stay inside the encrypted
      // session. key_id is not secret (it is in the DASH manifest).
      // Checklist #40: the LEGACY_CLEARKEY_INLINE rollback is closed.
      // It defaulted off, current Viewer/Admin/web/iOS all fetch the
      // license URL, and re-exposing key_data in public lists is not
      // an acceptable rollback any more; old APKs lose ClearKey lines
      // only (other lines unaffected) and must update.
      key_id: keyId || null,
      key_data: null,
      has_clearkey: Boolean(keyId && keyData),
      clearkey_license_url: keyId && keyData
        ? publicOrigin.replace(/\/+$/, "") + "/p/" + sessionToken + "/clearkey"
        : null,
      use_webview: false,
      webview_url: null,
      is_active: true,
      priority: link.priority,
      available_from: link.available_from,
      expires_at: new Date(session.e * 1000).toISOString(),
      session_expires_at: new Date(session.e * 1000).toISOString(), // B3-53
      health_status: link.health_status,
      protected_proxy: true,
    };

  };
  const output = [];
  for (let i = 0; i < candidates.length && output.length < 100; i += 8) {
    const batch = await Promise.all(candidates.slice(i, i + 8).map(processLink));
    for (const row of batch) if (row && output.length < 100) output.push(row);
  }

  return output.sort(compareLinks);
}

const WORKER_IP_HOST_ALIASES = Object.freeze({
  "193.47.62.41": "fawa41-origin.nyeinchanaung.us.ci",
  "193.47.62.44": "fawa44-origin.nyeinchanaung.us.ci",
  "193.47.62.55": "fawa55-origin.nyeinchanaung.us.ci",
  "193.47.62.59": "fawa59-origin.nyeinchanaung.us.ci",
});

function workerFetchUrl(value) {
  const url = value instanceof URL ? new URL(value.toString()) : new URL(value);
  const alias = WORKER_IP_HOST_ALIASES[url.hostname];
  if (alias) url.hostname = alias;
  return url;
}

function publicMediaTarget(value) {
  const target = workerFetchUrl(value);
  const host = target.hostname.toLowerCase().replace(/\.$/, "");
  const mediaPorts = new Set(["", "80", "443", "1935", "554", "7000", "7059", "7060", "8000", "8080", "8081", "8443", "8888"]);
  if (!["http:", "https:"].includes(target.protocol) || target.username || target.password ||
      !mediaPorts.has(target.port) ||
      !host.includes(".") || host.includes(":") || /^(?:\d+\.){3}\d+$/.test(host) ||
      /(?:^|\.)(?:localhost|local|internal|onion|lan|home|corp|test|invalid|example|alt|arpa)\.?$/.test(host)) {
    throw new Error("Invalid upstream media target.");
  }
  return target;
}

function isFawaSession(session) {
  const referer = String(session?.r || "").toLowerCase();
  const origin = String(session?.o || "").toLowerCase();
  return referer.includes("fawanews.") || origin.includes("fawanews.");
}

// #74: the bad-token negative cache must key on the decrypt-secret
// generation too, or toggling the legacy grace window (or rotating
// a secret) stays poisoned by earlier 410s until the cache TTL.
const DECRYPT_FINGERPRINTS = new Map();
async function decryptSecretsFingerprint(secrets) {
  const joined = secrets.join("\0");
  let fingerprint = DECRYPT_FINGERPRINTS.get(joined);
  if (!fingerprint) {
    const digest = await crypto.subtle.digest("SHA-256",
      new TextEncoder().encode("decrypt-gen-v1:" + joined));
    fingerprint = bytesToBase64Url(new Uint8Array(digest)).slice(0, 12);
    if (DECRYPT_FINGERPRINTS.size < 8)
      DECRYPT_FINGERPRINTS.set(joined, fingerprint);
  }
  return fingerprint;
}
async function handleProtectedPlayback(request, sessionToken, childPath, env) {
  const backendSecret = env.PLAYBACK_BACKEND_SECRET?.trim() || "";
  if (!backendSecret && !env.PLAYBACK_SESSION_SECRET?.trim()) {
    return json({ error: "Protected playback is unavailable." }, 503);
  }

  const decryptSecrets = playbackSessionDecryptSecrets(env, backendSecret);
  const decryptGeneration = await decryptSecretsFingerprint(decryptSecrets);
  // B3-04: cheap shape check + negative cache + per-IP invalid bucket
  // before any key derivation/decrypt work. No KV.
  if (sessionToken.length < 40 || sessionToken.length > 8192 ||
      completedCacheGet("bad-token:" + decryptGeneration + ":" +
        sessionToken.slice(0, 64) + ":" + sessionToken.length)) {
    return json({ error: "Invalid or expired playback session." }, 410,
      { "Cache-Control": "no-store" });
  }
  const invalidIp = request.headers.get("CF-Connecting-IP") || "unknown";
  if ((INVALID_TOKEN_COUNTS.get(invalidIp)?.count || 0) >= 60 &&
      INVALID_TOKEN_COUNTS.get(invalidIp).until > Date.now()) {
    return json({ error: "Too many invalid playback sessions." }, 429,
      { "Cache-Control": "no-store", "Retry-After": "60" });
  }
  let session;
  try {
    session = await decryptPlaybackSession(sessionToken, decryptSecrets);
  } catch (_) {
    completedCacheSet("bad-token:" + decryptGeneration + ":" +
        sessionToken.slice(0, 64) + ":" + sessionToken.length, true, 60000);
    const nowMs = Date.now();
    const prior = INVALID_TOKEN_COUNTS.get(invalidIp);
    if (INVALID_TOKEN_COUNTS.size >= 4096 && !prior) {
      // B-14: bounded expiry sweep so the throttle cannot die for the
      // isolate lifetime once 4,096 IPs have been seen.
      let scanned = 0;
      for (const [k, v] of INVALID_TOKEN_COUNTS) {
        if (!v || v.until <= nowMs) INVALID_TOKEN_COUNTS.delete(k);
        if (++scanned >= 512) break;
      }
      while (INVALID_TOKEN_COUNTS.size >= 4096)
        INVALID_TOKEN_COUNTS.delete(INVALID_TOKEN_COUNTS.keys().next().value);
    }
    if (INVALID_TOKEN_COUNTS.size < 4096 || prior) {
      INVALID_TOKEN_COUNTS.set(invalidIp, {
        count: prior && prior.until > nowMs ? prior.count + 1 : 1,
        until: nowMs + 60000,
      });
    }
    return json({ error: "Invalid or expired playback session." }, 410, {
      "Cache-Control": "no-store",
    });
  }

  const nowSeconds = Math.floor(Date.now() / 1000);
  if (
    !session.u || !session.k || !Number.isFinite(session.e) ||
    session.e <= nowSeconds
  ) {
    return json({ error: "Playback session expired." }, 410, {
      "Cache-Control": "no-store",
    });
  }

  // B3-19 network binding (see playbackNetworkHash): hard only when the
  // operator enables PLAYBACK_BIND_IP=1, otherwise mismatch shrinks the
  // distinct-IP budget in claimPlaybackBudget. Checked before the
  // ClearKey license too: the license is the most sensitive part of
  // the session and must not bypass the bind.
  let networkMismatch = false;
  if (session.n) {
    const matches = await playbackNetworkMatches(request, env, session.n);
    // Checklist #20: an unknown current network (matches === null) no
    // longer counts as a match. Soft mode only shrinks budgets; hard
    // mode (PLAYBACK_BIND_IP=1, operator opt-in) fails closed, so a
    // proxy stripping the client IP cannot bypass the bind. Device
    // binding stays partial: Media3/Shaka/mpv segment requests cannot
    // all carry an installation header yet, so network is the bindable
    // signal that works for old APKs unchanged.
    networkMismatch = matches !== true;
    if (networkMismatch && env.PLAYBACK_BIND_IP === '1') {
      return json({ error: "Playback session network mismatch. Reload the stream list." }, 403,
        { "Cache-Control": "no-store" });
    }
  }
  if (childPath === "clearkey") {
    return handleClearKeyLicense(request, env, session, sessionToken,
      networkMismatch);
  }

  if (!(await allowRequest(request, env, "playback:" + sessionToken.slice(0, 22), 360))) {
    return json({ error: "Too many media requests for this playback session." }, 429, {
      "Cache-Control": "no-store", "Retry-After": "60",
    });
  }
  const verifiedRelayIp = await signedRelayClientIp(request, env);
  const budget = claimPlaybackBudget(request, sessionToken, env, verifiedRelayIp, session.e, networkMismatch);
  if (!budget.ok) {
    return json({ error: "Playback session limit reached. Reload the stream list." }, 429, {
      "Cache-Control": "no-store", "Retry-After": "60",
    });
  }

  let upstreamUrl;
  try {
    upstreamUrl = await resolveProtectedTarget(
      childPath,
      session,
      request.url,
    );
  } catch (_) {
    budget.release(); // B-3 invalid child path must not leak the slot
    return json({ error: "Invalid protected media URL." }, 400);
  }

  let upstream;
  try {
    // Cloudflare Workers cannot subrequest raw IP-literal URLs. Known Fawa
    // origins are routed through DNS-only A-record aliases in our zone while
    // the protected session keeps the original URL private.
    upstream = publicMediaTarget(upstreamUrl);
  } catch (_) {
    budget.release();
    return json({ error: "Invalid upstream URL." }, 400);
  }

  const headers = new Headers();
  const fawa = isFawaSession(session);
  headers.set(
    "Accept",
    fawa
      ? "application/vnd.apple.mpegurl,application/x-mpegURL,video/*,*/*;q=0.8"
      : (request.headers.get("Accept") || "*/*").slice(0, 256),
  );
  headers.set(
    "User-Agent",
    fawa
      ? "Mozilla/5.0 (Linux; Android 13; Mobile) AppleWebKit/537.36 Chrome/140.0 Mobile Safari/537.36"
      : (request.headers.get("User-Agent") ||
          "Mozilla/5.0 NCA-Protected-Playback").slice(0, 512),
  );
  const range = request.headers.get("Range");
  if (session.r) headers.set("Referer", session.r);
  if (session.o) headers.set("Origin", session.o);

  const requestedPath = upstream.pathname.toLowerCase();
  const requestedSessionType = String(session.t || "auto").toLowerCase();
  const liveManifestRequest =
    requestedPath.endsWith(".m3u8") ||
    requestedPath.endsWith(".mpd") ||
    (!childPath &&
      ["hls", "m3u8", "dash", "mpd"].includes(requestedSessionType));

  if (liveManifestRequest) {
    headers.set("Cache-Control", "no-cache");
    headers.set("Pragma", "no-cache");
  }
  // B2-27: manifests are rewritten whole; a Range/206 would corrupt
  // headers. Forward Range only for media segments.
  if (!liveManifestRequest && range &&
      /^bytes=(?:\d*-\d*)(?:,\s*\d*-\d*)*$/.test(range.trim()) && range.length <= 128) {
    headers.set("Range", range.trim());
  }

  const controller = new AbortController();
  const signal = AbortSignal.any([request.signal, controller.signal]);
  let timer = setTimeout(() => controller.abort(), MEDIA_HEADER_TIMEOUT_MS);
  let mediaStreaming = false;
  try {
    const fetchOptions = {
      method: request.method, headers, redirect: "manual", signal,
    };
    if (liveManifestRequest) fetchOptions.cache = "no-store";
    let response;
    for (let hop = 0; hop <= 4; hop++) {
      response = await fetch(upstream, fetchOptions);
      if (![301, 302, 303, 307, 308].includes(response.status)) break;
      const location = response.headers.get("Location");
      await response.body?.cancel();
      if (!location || hop === 4) throw new Error("Could not resolve upstream media redirect.");
      const nextUpstream = publicMediaTarget(new URL(location, upstream));
      if (nextUpstream.origin !== upstream.origin) {
        headers.delete("Referer"); headers.delete("Origin"); // B3-22
      }
      upstream = nextUpstream;
    }
    clearTimeout(timer);
    // Aggregate only safe failure categories. Never log the URL, encrypted
    // session token, headers, manifests, key IDs, or media bytes.
    if (!response.ok) {
      console.warn("nca_protected_media_failure", JSON.stringify({
        phase: childPath ? "segment" : "manifest",
        status: response.status,
        stream_type: ["dash","mpd","hls","m3u8","flv","mp4"]
          .includes(String(session.t || "").toLowerCase())
            ? String(session.t).toLowerCase() : "other",
        kind: "upstream_http",
      }));
    }
    const contentType = (response.headers.get("Content-Type") || "").toLowerCase();
    const finalUrl = response.url || upstream.toString();
    const path = new URL(finalUrl).pathname.toLowerCase();
    const isRootRequest = !childPath;
    const sessionType = String(session.t || "auto").toLowerCase();
    const isHls =
      contentType.includes("mpegurl") ||
      path.endsWith(".m3u8") ||
      (isRootRequest && (sessionType === "hls" || sessionType === "m3u8"));
    const isDash =
      contentType.includes("dash+xml") ||
      path.endsWith(".mpd") ||
      (isRootRequest && (sessionType === "dash" || sessionType === "mpd"));

    if (request.method === "GET" && response.ok && (isDash || isHls)) {
      timer = setTimeout(() => controller.abort(), MANIFEST_BODY_TIMEOUT_MS);
    }

    if (request.method === "GET" && (response.ok || response.status === 206) && isDash) {
      const manifest = await readBoundedText(response, MAX_METADATA_BYTES);
      const rewritten = await rewriteDashManifest(
        manifest,
        finalUrl,
        sessionToken,
        session.k,
        new URL(request.url).origin,
      );
      return new Response(rewritten, {
        status: 200,
        headers: {
          ...corsHeaders(),
          "Content-Type": "application/dash+xml",
          "Cache-Control": "no-store, max-age=0",
        },
      });
    }

    if (request.method === "GET" && (response.ok || response.status === 206) && isHls) {
      const playlist = await readBoundedText(response, MAX_METADATA_BYTES);
      const rewritten = await rewriteHlsPlaylist(
        playlist,
        finalUrl,
        sessionToken,
        session.k,
        new URL(request.url).origin,
      );
      return new Response(rewritten, {
        status: 200,
        headers: {
          ...corsHeaders(),
          "Content-Type": "application/vnd.apple.mpegurl",
          "Cache-Control": "no-store, max-age=0",
        },
      });
    }

    const outHeaders = new Headers(corsHeaders());
    outHeaders.set("Cache-Control", "no-store, max-age=0");
    for (const name of [
      "Content-Type", "Content-Length", "Content-Range", "Accept-Ranges",
      "ETag", "Last-Modified",
    ]) {
      const value = response.headers.get(name);
      if (value) outHeaders.set(name, value);
    }

    // Header timeout ends when headers arrive. Continuous FLV and segment
    // bodies retain client cancellation but have no fixed lifetime deadline.
    mediaStreaming = request.method !== "HEAD";
    const body = request.method === "HEAD" || !response.body
      ? null : countPlaybackBytes(response.body, budget);
    return new Response(body, {
      status: response.status,
      headers: outHeaders,
    });
  } catch (_) {
    console.warn("nca_protected_media_failure", JSON.stringify({
      phase: childPath ? "segment" : "manifest",
      stream_type: ["dash","mpd","hls","m3u8","flv","mp4"]
        .includes(String(session.t || "").toLowerCase())
          ? String(session.t).toLowerCase() : "other",
      kind: signal.aborted ? "timeout_or_cancelled" : "upstream_or_manifest_error",
    }));
    return json({ error: signal.aborted
      ? "Playback upstream timed out or was cancelled."
      : "Playback upstream unavailable." }, signal.aborted ? 504 : 502, {
      "Cache-Control": "no-store",
    });
  } finally {
    clearTimeout(timer);
    if (!mediaStreaming) {
      controller.abort();
      budget.release();
    }
  }
}

const PLAYBACK_BUDGETS = new Map();
const PLAYBACK_MAX_CONCURRENT = 12;
const PLAYBACK_MAX_DISTINCT_IPS = 4;
const PLAYBACK_MAX_BYTES = 8 * 1024 * 1024 * 1024;
function claimPlaybackBudget(request, sessionToken, env = null, verifiedRelayIp = null, sessionExpirySeconds = null, networkMismatch = false) {
  // Per-isolate abuse budget for one bearer session: concurrency, distinct
  // client IPs and total bytes. Generous for one viewer (incl. mobile IP
  // changes and relay hops); a hotlinked token hits these quickly.
  const id = sessionToken.slice(0, 22);
  const now = Date.now();
  // B2-19 (free alternative to paid WAF/DO global limiting): hard-cap
  // the per-isolate map with expiry + oldest-first eviction. No KV
  // writes, no paid add-on; limits still multiply across isolates,
  // which is the accepted free-plan trade-off (owner decision).
  // B3-19: never evict unexpired/active entries; shed new sessions.
  if (PLAYBACK_BUDGETS.size > 4096) {
    let scanned = 0;
    for (const [key, value] of PLAYBACK_BUDGETS) {
      if (value.expiresAt <= now && value.active === 0) PLAYBACK_BUDGETS.delete(key);
      if (++scanned >= 512) break;
    }
  }
  let entry = PLAYBACK_BUDGETS.get(id);
  if ((!entry || entry.expiresAt <= now) && PLAYBACK_BUDGETS.size >= 8192 && !entry) {
    return { ok: false, entry: { active: 0, bytes: 0, ips: new Set() }, release: () => {} };
  }
  if (!entry || entry.expiresAt <= now) {
    const sessionExpiry = Number(sessionExpirySeconds) * 1000;
    entry = { active: 0, bytes: 0, ips: new Set(),
      expiresAt: Number.isFinite(sessionExpiry) && sessionExpiry > now
        ? sessionExpiry : now + 2 * 60 * 60 * 1000 };
    PLAYBACK_BUDGETS.set(id, entry);
  }
  const ip = verifiedRelayIp || request.headers.get("CF-Connecting-IP") || "unknown";
  // B3-05: only a *signed* relay request is exempt from distinct-IP
  // counting (its real client IP counts instead). Unsigned relay claims
  // count as direct. Legacy exemption only when no signing secret is set.
  const countsIp = verifiedRelayIp ? true
    : !(isRelayedRequest(request) && !env?.RELAY_SIGNING_SECRET?.trim());
  const distinctIps = countsIp && !entry.ips.has(ip)
    ? entry.ips.size + 1 : entry.ips.size;
  let released = false;
  const release = () => {
    if (released) return;
    released = true;
    entry.active = Math.max(0, entry.active - 1);
  };
  const maxDistinctIps = networkMismatch ? 2 : PLAYBACK_MAX_DISTINCT_IPS;
  if (entry.active >= PLAYBACK_MAX_CONCURRENT ||
      distinctIps > maxDistinctIps ||
      entry.bytes >= PLAYBACK_MAX_BYTES) {
    // B2-19: a REJECTED claim must not pollute the budget — the IP is
    // recorded only after a successful claim, so rejected IPs cannot
    // block the legitimate viewer who owns the session.
    return { ok: false, entry, release };
  }
  if (countsIp) entry.ips.add(ip);
  entry.active += 1;
  return { ok: true, entry, release };
}
function countPlaybackBytes(body, budget) {
  const reader = body.getReader();
  let idleTimer = null; // B-18
  return new ReadableStream({
    async pull(controller) {
      try {
        // B3-20: 30s idle-progress deadline; trickle cannot hold a slot.
        const { done, value } = await Promise.race([reader.read(),
          new Promise((_, reject) => {
            clearTimeout(idleTimer);
            idleTimer = setTimeout(
              () => reject(new Error("Media body idle timeout.")), 30000);
          })]);
        clearTimeout(idleTimer);
        if (done) { budget.release(); controller.close(); return; }
        budget.entry.bytes += value.byteLength;
        if (budget.entry.bytes > PLAYBACK_MAX_BYTES) {
          budget.release();
          await reader.cancel().catch(() => {});
          controller.error(new Error("Playback byte budget exceeded."));
          return;
        }
        controller.enqueue(value);
      } catch (error) {
        clearTimeout(idleTimer);
        budget.release();
        await reader.cancel().catch(() => {}); // B-18 close upstream on idle timeout
        controller.error(error);
      }
    },
    cancel(reason) {
      clearTimeout(idleTimer);
      budget.release();
      return reader.cancel(reason).catch(() => {});
    },
  });
}
async function handleClearKeyLicense(request, env, session, sessionToken, networkMismatch = false) {
  if (!['GET','POST'].includes(request.method)) {
    return json({ error: "Method not allowed." }, 405,
      { "Cache-Control": "no-store", Allow: "GET, POST" });
  }
  if (!session.kid || !session.key) {
    return json({ error: "No ClearKey license for this session." }, 404,
      { "Cache-Control": "no-store" });
  }
  if (!(await allowRequest(request, env,
      "clearkey:" + sessionToken.slice(0, 22), networkMismatch ? 5 : 30))) {
    return json({ error: "Too many license requests." }, 429,
      { "Cache-Control": "no-store", "Retry-After": "60" });
  }
  const hexBytes = (value) => /^[a-f0-9]{32}$/i.test(value)
    ? Uint8Array.from(value.match(/../g), (pair) => parseInt(pair, 16)) : null;
  const kid = hexBytes(session.kid);
  const key = hexBytes(session.key);
  if (!kid || !key) {
    return json({ error: "ClearKey license is unavailable." }, 502,
      { "Cache-Control": "no-store" });
  }
  // Standard ClearKey JWK license response (W3C EME Clear Key).
  return json({ keys: [{ kty: "oct", kid: bytesToBase64Url(kid),
    k: bytesToBase64Url(key) }], type: "temporary" },
    200, { "Cache-Control": "no-store, max-age=0",
      "Referrer-Policy": "no-referrer", "X-Content-Type-Options": "nosniff" });
}

async function resolveProtectedTarget(childPath, session, requestUrl) {
  if (!childPath) return session.u;

  const direct = childPath.match(/^([A-Za-z0-9_-]+)$/);
  if (direct) {
    return decryptTarget(direct[1], session.k);
  }

  const base = childPath.match(
    /^b\/([A-Za-z0-9_-]+)(?:\/(.*))?$/,
  );
  if (!base) throw new Error("Unsupported protected media path.");

  const rawBase = await decryptTarget(base[1], session.k);
  const anchor = new URL(rawBase);
  if (anchor.protocol !== "http:" && anchor.protocol !== "https:") {
    throw new Error("Unsupported protected base URL.");
  }

  const tail = base[2] || "";
  if (!tail) return anchor.toString();

  const target = new URL(tail, anchor);
  if (target.origin !== anchor.origin) {
    throw new Error("Protected media origin mismatch.");
  }

  const allowedPath = anchor.pathname.endsWith("/")
    ? anchor.pathname
    : anchor.pathname.slice(0, anchor.pathname.lastIndexOf("/") + 1);
  if (allowedPath && !target.pathname.startsWith(allowedPath)) {
    throw new Error("Protected media path escaped its base.");
  }
  // B-17: tail is media only (extension allowlist, DASH templates
  // allowed); incoming query params are never merged — signed params
  // live inside the sealed base URL.
  const tailPath = decodeURIComponent(target.pathname);
  if (!/\.(?:ts|m4s|mp4|m4v|m4a|mp3|aac|webm|mov|m3u8|mpd|key)$/i.test(tailPath) &&
      !tailPath.includes('$')) {
    throw new Error("Protected media tail type not allowed.");
  }
  target.search = anchor.search;
  return target.toString();
}

async function rewriteHlsPlaylist(
  text,
  baseUrl,
  sessionToken,
  sessionKey,
  publicOrigin,
) {
  const lines = text.split(/\r?\n/);
  const output = new Array(lines.length);
  const importedKey = await importTargetKey(sessionKey);
  // B3-20: bounded parallel batches; one invalid line is dropped, not fatal.
  for (let i = 0; i < lines.length; i += 16) {
    await Promise.all(lines.slice(i, i + 16).map(async (original, offset) => {
      const line = original.trim();
      if (!line) { output[i + offset] = original; return; }
      try {
        if (line.startsWith("#")) {
          output[i + offset] = await rewriteHlsTagUris(
            original, baseUrl, sessionToken, sessionKey, publicOrigin, importedKey);
          return;
        }
        const absolute = new URL(line, baseUrl).toString();
        const sealed = await encryptTarget(absolute, sessionKey, importedKey);
        output[i + offset] =
          publicOrigin.replace(/\/+$/, "") + "/p/" + sessionToken + "/" + sealed;
      } catch {
        output[i + offset] = "# invalid line removed"; // B-16 never leak raw URL
      }
    }));
  }
  return output.join("\n");
}

async function rewriteHlsTagUris(
  line,
  baseUrl,
  sessionToken,
  sessionKey,
  publicOrigin,
  importedKey = null,
) {
  // B2-31: attribute-aware rewrite. URI (any case/spacing) is sealed;
  // any other attribute carrying an absolute URL is dropped so it
  // cannot leak the upstream origin.
  const regex = /([A-Za-z0-9_-]+)\s*=\s*(["'])([^"']*)\2/g;
  let match;
  let cursor = 0;
  let result = "";
  while ((match = regex.exec(line)) !== null) {
    const name = match[1].toUpperCase();
    const value = match[3];
    if (name === 'URI') {
      result += line.slice(cursor, match.index);
      const absolute = new URL(value, baseUrl).toString();
      const sealed = await encryptTarget(absolute, sessionKey, importedKey);
      result += 'URI=' + match[2] + publicOrigin.replace(/\/+$/, "") +
        "/p/" + sessionToken + "/" + sealed + match[2];
    } else if (/^https?:\/\//i.test(value.trim())) {
      result += line.slice(cursor, match.index).replace(/,\s*$/, '');
      // drop the attribute entirely
    } else {
      result += line.slice(cursor, match.index + match[0].length);
    }
    cursor = match.index + match[0].length;
  }
  return result + line.slice(cursor);
}

async function rewriteDashManifest(
  text,
  manifestUrl,
  sessionToken,
  sessionKey,
  publicOrigin,
) {
  const origin = publicOrigin.replace(/\/+$/, "");
  let rewritten = text;
  const hadRootBaseUrl = hasRootDashBaseUrl(text);

  rewritten = await rewriteDashBaseUrls(
    rewritten,
    manifestUrl,
    sessionToken,
    sessionKey,
    origin,
  );

  // A manifest can have BaseURL only inside one Representation/AdaptationSet.
  // Other siblings would then resolve relative media directly against the
  // protected manifest URL and miss the session route. Inject a protected
  // MPD-level base whenever the original manifest had no root-level BaseURL.
  if (!hadRootBaseUrl) {
    const manifestDirectory = new URL(".", manifestUrl).toString();
    const protectedBase = await protectDashBaseReference(
      manifestDirectory,
      manifestUrl,
      sessionToken,
      sessionKey,
      origin,
    );
    rewritten = rewritten.replace(
      /<MPD\b[^>]*>/i,
      (rootTag) =>
        rootTag + "<BaseURL>" + escapeXmlText(protectedBase) + "</BaseURL>",
    );
  }

  rewritten = await replaceAsync(
    rewritten,
    /\b(media|initialization|sourceURL|index|href|xlink:href)\s*=\s*(["'])([^"']+)\2/gi,
    async (match, name, quote, rawValue) => {
      const value = decodeXmlText(rawValue.trim());
      if (!isDashExternalReference(value)) return match;
      const protectedValue = await protectDashReference(
        value,
        manifestUrl,
        sessionToken,
        sessionKey,
        origin,
      );
      return name + "=" + quote + escapeXmlAttribute(protectedValue, quote) + quote;
    },
  );

  rewritten = await replaceAsync(
    rewritten,
    /<(Location|PatchLocation)(\b[^>]*)>([\s\S]*?)<\/\1>/gi,
    async (match, tagName, attributes, rawValue) => {
      const value = decodeXmlText(stripXmlText(rawValue));
      if (!value || value.startsWith("#") || /^urn:/i.test(value)) {
        return match;
      }
      const protectedValue = await protectDashReference(
        value,
        manifestUrl,
        sessionToken,
        sessionKey,
        origin,
      );
      return "<" + tagName + (attributes || "") + ">" +
        escapeXmlText(protectedValue) + "</" + tagName + ">";
    },
  );

  return rewritten;
}

async function rewriteDashBaseUrls(
  text,
  manifestUrl,
  sessionToken,
  sessionKey,
  publicOrigin,
) {
  const source = String(text || "");
  const root = /<MPD\b[^>]*>/i.exec(source);
  const rootEnd = root ? (root.index || 0) + root[0].length : -1;
  const afterRoot = rootEnd >= 0 ? source.slice(rootEnd) : "";
  const firstPeriod = /<Period\b/i.exec(afterRoot);
  const firstPeriodIndex = firstPeriod
    ? rootEnd + firstPeriod.index
    : source.length;

  const regex = /<BaseURL(\b[^>]*)>([\s\S]*?)<\/BaseURL>/gi;
  let result = "";
  let cursor = 0;
  let match;

  while ((match = regex.exec(source)) !== null) {
    result += source.slice(cursor, match.index);
    const attributes = match[1] || "";
    const rawValue = match[2];
    const value = decodeXmlText(stripXmlText(rawValue));
    const isRootLevel =
      rootEnd >= 0 &&
      match.index >= rootEnd &&
      match.index < firstPeriodIndex;

    if (!value || value.startsWith("#") || /^urn:/i.test(value)) {
      result += match[0];
    } else if (
      isRootLevel ||
      isDashExternalReference(value)
    ) {
      const protectedValue = await protectDashBaseReference(
        value,
        manifestUrl,
        sessionToken,
        sessionKey,
        publicOrigin,
      );
      result += "<BaseURL" + attributes + ">" +
        escapeXmlText(protectedValue) + "</BaseURL>";
    } else {
      // Nested relative BaseURL values must stay relative to their protected
      // parent. Resolving each one against manifestUrl discards hierarchy.
      result += match[0];
    }

    cursor = match.index + match[0].length;
  }

  return result + source.slice(cursor);
}

function isDashExternalReference(value) {
  return isAbsoluteHttpReference(value) || /^\//.test(String(value || ""));
}

async function protectDashBaseReference(
  value,
  manifestUrl,
  sessionToken,
  sessionKey,
  publicOrigin,
) {
  const absolute = new URL(value, manifestUrl).toString();
  const parts = splitDashTemplateBase(absolute);
  const sealed = await encryptTarget(parts.base, sessionKey);
  return publicOrigin + "/p/" + sessionToken + "/b/" + sealed + "/" + parts.tail;
}

async function protectDashReference(
  value,
  manifestUrl,
  sessionToken,
  sessionKey,
  publicOrigin,
) {
  const absolute = new URL(value, manifestUrl).toString();
  if (absolute.includes("$")) {
    const parts = splitDashTemplateBase(absolute);
    const sealedBase = await encryptTarget(parts.base, sessionKey);
    return publicOrigin + "/p/" + sessionToken + "/b/" +
      sealedBase + "/" + parts.tail;
  }

  const sealed = await encryptTarget(absolute, sessionKey);
  return publicOrigin + "/p/" + sessionToken + "/" + sealed;
}

function splitDashTemplateBase(absolute) {
  const marker = absolute.indexOf("$");
  if (marker < 0) {
    return { base: absolute, tail: "" };
  }

  const parsed = new URL(absolute);
  const prefix = absolute.slice(0, marker);
  const slash = prefix.lastIndexOf("/");
  const minimum = parsed.origin.length;
  if (slash < minimum) {
    throw new Error("Unsupported DASH template URL.");
  }

  // B-17: template query (signed params) moves into the sealed base,
  // never travels as an incoming query the caller could alter.
  return {
    base: absolute.slice(0, slash + 1) + parsed.search,
    tail: absolute.slice(slash + 1).split('?')[0],
  };
}

function hasRootDashBaseUrl(text) {
  const source = String(text || "");
  const root = /<MPD\b[^>]*>/i.exec(source);
  if (!root) return false;

  const start = (root.index || 0) + root[0].length;
  const remainder = source.slice(start);
  const firstPeriod = /<Period\b/i.exec(remainder);
  const rootChildren = firstPeriod
    ? remainder.slice(0, firstPeriod.index)
    : remainder;

  return /<BaseURL\b/i.test(rootChildren);
}

function isAbsoluteHttpReference(value) {
  return /^https?:\/\//i.test(value) || /^\/\//.test(value);
}

function stripXmlText(value) {
  return String(value || "").replace(/<[^>]*>/g, "").trim();
}

function decodeXmlText(value) {
  return String(value || "")
    .replace(/&amp;/gi, "&")
    .replace(/&quot;/gi, '"')
    .replace(/&apos;/gi, "'")
    .replace(/&lt;/gi, "<")
    .replace(/&gt;/gi, ">");
}

function escapeXmlText(value) {
  return String(value || "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;");
}

function escapeXmlAttribute(value, quote) {
  let result = escapeXmlText(value);
  if (quote === '"') result = result.replace(/"/g, "&quot;");
  if (quote === "'") result = result.replace(/'/g, "&apos;");
  return result;
}

async function replaceAsync(input, regex, replacer) {
  // B3-20: collect matches, replace in bounded parallel batches.
  const matches = [];
  regex.lastIndex = 0;
  let match;
  while ((match = regex.exec(input)) !== null) {
    matches.push(match);
    if (match[0].length === 0) regex.lastIndex += 1;
  }
  const replacements = new Array(matches.length);
  for (let i = 0; i < matches.length; i += 16) {
    await Promise.all(matches.slice(i, i + 16).map(async (entry, offset) => {
      try { replacements[i + offset] = await replacer(...entry); }
      catch { replacements[i + offset] = ''; } // B-16 drop, never raw upstream
    }));
  }
  let result = "";
  let cursor = 0;
  matches.forEach((entry, index) => {
    result += input.slice(cursor, entry.index) + replacements[index];
    cursor = entry.index + entry[0].length;
  });
  return result + input.slice(cursor);
}

const PLAYBACK_KEY_CACHE = new Map();
async function playbackSessionKey(secret) {
  const cachedKey = PLAYBACK_KEY_CACHE.get(secret);
  if (cachedKey) return cachedKey;
  const promise = playbackSessionKeyOnce(secret);
  if (PLAYBACK_KEY_CACHE.size < 8) PLAYBACK_KEY_CACHE.set(secret, promise);
  return promise;
}
async function playbackSessionKeyOnce(secret) {
  const material = await crypto.subtle.digest(
    "SHA-256",
    new TextEncoder().encode(
      "nca-playback-key-v1:" + String(secret || ""),
    ),
  );
  return crypto.subtle.importKey(
    "raw",
    material,
    { name: "AES-GCM" },
    false,
    ["encrypt", "decrypt"],
  );
}

// B2-11: playback sessions get their OWN secret so rotating the gateway
// read/write secrets no longer invalidates in-flight playback/ClearKey
// sessions. PLAYBACK_SESSION_SECRET is optional: unset keeps the legacy
// behaviour (encrypt with the gateway secret). Decrypt accepts, in
// order, the dedicated secret, the legacy gateway secret (sessions
// minted before the dedicated secret was set, max 2h), and
// PLAYBACK_SESSION_SECRET_OLD during a dedicated-secret rotation.
function playbackSessionSecret(env, backendSecret) {
  return env?.PLAYBACK_SESSION_SECRET?.trim() || backendSecret;
}
function playbackSessionDecryptSecrets(env, backendSecret) {
  // B3-03/#74: dual-accept now ends by default. Once a dedicated
  // PLAYBACK_SESSION_SECRET is set, sessions minted under the legacy
  // gateway secret are accepted only during an explicit grace window
  // (PLAYBACK_SESSION_LEGACY_DECRYPT=1, set it before rotating and
  // remove it after the 2h session TTL). With no dedicated secret the
  // gateway secret IS the mint secret, so it must stay accepted or
  // every session breaks; that state ends by setting the dedicated
  // secret (ops), not by code alone.
  const dedicated = env?.PLAYBACK_SESSION_SECRET?.trim();
  const legacy = !dedicated ||
      env?.PLAYBACK_SESSION_LEGACY_DECRYPT === '1'
    ? backendSecret : null;
  return [...new Set([
    env?.PLAYBACK_SESSION_SECRET?.trim(),
    legacy,
    env?.PLAYBACK_SESSION_SECRET_OLD?.trim(),
  ].filter(Boolean))];
}

async function encryptPlaybackSession(session, secret) {
  const key = await playbackSessionKey(secret);
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const plain = new TextEncoder().encode(JSON.stringify(session));
  const ciphertext = new Uint8Array(await crypto.subtle.encrypt(
    {
      name: "AES-GCM",
      iv,
      additionalData: PLAYBACK_SESSION_AAD,
      tagLength: 128,
    },
    key,
    plain,
  ));
  const combined = new Uint8Array(iv.length + ciphertext.length);
  combined.set(iv, 0);
  combined.set(ciphertext, iv.length);
  return bytesToBase64Url(combined);
}

async function decryptPlaybackSession(token, secrets) {
  const combined = base64UrlToBytes(token);
  if (combined.length <= 28) throw new Error("Invalid playback token.");
  const iv = combined.slice(0, 12);
  const ciphertext = combined.slice(12);
  const candidates = Array.isArray(secrets) ? secrets : [secrets];
  let lastError = null;
  for (const secret of candidates) {
    try {
      const key = await playbackSessionKey(secret);
      const plain = await crypto.subtle.decrypt(
        {
          name: "AES-GCM",
          iv,
          additionalData: PLAYBACK_SESSION_AAD,
          tagLength: 128,
        },
        key,
        ciphertext,
      );
      const session = JSON.parse(new TextDecoder().decode(plain));
      if (!session || typeof session !== "object") {
        throw new Error("Invalid playback session.");
      }
      return session;
    } catch (error) {
      lastError = error;
    }
  }
  throw lastError || new Error("Invalid playback session.");
}

async function importTargetKey(sessionKey) {
  return crypto.subtle.importKey(
    "raw", base64UrlToBytes(sessionKey), { name: "AES-GCM" }, false, ["encrypt"]);
}
async function encryptTarget(targetUrl, sessionKey, importedKey = null) {
  const key = importedKey || await importTargetKey(sessionKey);
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const encoded = new TextEncoder().encode(targetUrl);
  const ciphertext = new Uint8Array(await crypto.subtle.encrypt(
    { name: "AES-GCM", iv }, key, encoded,
  ));
  const combined = new Uint8Array(iv.length + ciphertext.length);
  combined.set(iv, 0);
  combined.set(ciphertext, iv.length);
  return bytesToBase64Url(combined);
}

async function decryptTarget(token, sessionKey) {
  const combined = base64UrlToBytes(token);
  if (combined.length <= 12) throw new Error("Invalid token.");
  const iv = combined.slice(0, 12);
  const ciphertext = combined.slice(12);
  const key = await crypto.subtle.importKey(
    "raw", base64UrlToBytes(sessionKey), { name: "AES-GCM" }, false, ["decrypt"],
  );
  const plain = await crypto.subtle.decrypt(
    { name: "AES-GCM", iv }, key, ciphertext,
  );
  return new TextDecoder().decode(plain);
}

function bytesToBase64Url(bytes) {
  let binary = "";
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/g, "");
}

function base64UrlToBytes(value) {
  const normalized = value.replace(/-/g, "+").replace(/_/g, "/");
  const padding = normalized.length % 4 === 0 ? "" : "=".repeat(4 - normalized.length % 4);
  const binary = atob(normalized + padding);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i += 1) bytes[i] = binary.charCodeAt(i);
  return bytes;
}

function isRelayedRequest(request) {
  // The Vercel network-backup relay identifies itself with a fixed UA and
  // an explicit header. Direct clients can spoof both, so this only ever
  // widens a *shared* bucket (never grants access); when
  // RELAY_SIGNING_SECRET is configured on both sides, a valid HMAC over
  // the original client IP replaces the shared bucket with a per-user one
  // and unsigned relay claims are treated as direct traffic.
  return request.headers.get("User-Agent") === "NCA-Relay/1.0" ||
    request.headers.get("X-NCA-Relay") === "vercel";
}
const RELAY_NONCES = new Map();
let relayHmacKeyCache = null;
// One verification per request: the nonce is single-use, so the
// several callers in one request (network bind, limiter, budget)
// must share the first result instead of replay-rejecting each other.
const RELAY_VERIFY_CACHE = new WeakMap();
function signedRelayClientIp(request, env) {
  let pending = RELAY_VERIFY_CACHE.get(request);
  if (!pending) {
    pending = verifySignedRelayClientIp(request, env);
    RELAY_VERIFY_CACHE.set(request, pending);
  }
  return pending;
}
async function verifySignedRelayClientIp(request, env) {
  const secret = env?.RELAY_SIGNING_SECRET?.trim();
  if (!secret || !isRelayedRequest(request)) return null;
  const ip = request.headers.get("X-NCA-Relay-Client-IP")?.trim() || "";
  const ts = request.headers.get("X-NCA-Relay-Ts")?.trim() || "";
  const signatureV2 = request.headers.get("X-NCA-Relay-Signature")?.trim() || "";
  // W2-13: the relay also sends a v3 signature binding the canonical
  // query string. When present it is authoritative (no v2 fallback,
  // or a captured v2 could be replayed with tampered query params);
  // v2-only requests stay accepted for relay rollback.
  const signatureV3 = request.headers.get("X-NCA-Relay-Signature-V3")?.trim() || "";
  const signature = signatureV3 || signatureV2;
  const nonce = request.headers.get("X-NCA-Relay-Nonce")?.trim() || "";
  if (!ip || ip.length > 64 || !/^\d{10}$/.test(ts) ||
      !/^[a-f0-9]{64}$/.test(signature)) return null;
  // B3-24: v2 binds method+path+nonce, 60s window, nonce replay cache.
  // #74: the legacy ip.ts form (180s, replayable inside its window)
  // is closed by default; the relay has sent v2 only since B3-24.
  // RELAY_LEGACY_SIGNATURE=1 reopens it for a rollback window only.
  const age = Math.abs(Date.now() / 1000 - Number(ts));
  let message;
  let nonceKey = null;
  if (/^[a-f0-9]{24}$/.test(nonce)) {
    if (age > 60) return null;
    nonceKey = nonce + ":" + ts;
    if (RELAY_NONCES.has(nonceKey)) return null;
    const url = new URL(request.url);
    if (signatureV3) {
      const canonicalQuery = [...url.searchParams.entries()]
        .sort(([a, av], [b, bv]) => a < b ? -1 : a > b ? 1 :
          av < bv ? -1 : av > bv ? 1 : 0)
        .map(([name, value]) =>
          encodeURIComponent(name) + "=" + encodeURIComponent(value))
        .join("&");
      const queryDigest = await crypto.subtle.digest("SHA-256",
        new TextEncoder().encode(canonicalQuery));
      const queryHash = Array.from(new Uint8Array(queryDigest),
        (byte) => byte.toString(16).padStart(2, "0")).join("");
      message = ["v3", request.method, url.pathname, queryHash, ip, ts, nonce].join(".");
    } else {
      message = ["v2", request.method, url.pathname, ip, ts, nonce].join(".");
    }
  } else if (env?.RELAY_LEGACY_SIGNATURE === '1') {
    if (age > 180) return null;
    message = ip + "." + ts;
  } else {
    return null;
  }
  if (!relayHmacKeyCache || relayHmacKeyCache.secret !== secret) {
    relayHmacKeyCache = { secret, key: await crypto.subtle.importKey("raw",
      new TextEncoder().encode(secret), { name: "HMAC", hash: "SHA-256" },
      false, ["sign"]) };
  }
  const mac = await crypto.subtle.sign("HMAC", relayHmacKeyCache.key,
    new TextEncoder().encode(message));
  const expected = Array.from(new Uint8Array(mac),
    (byte) => byte.toString(16).padStart(2, "0")).join("");
  let diff = 0;
  for (let i = 0; i < 64; i++) diff |= expected.charCodeAt(i) ^ signature.charCodeAt(i);
  if (diff !== 0) return null;
  // Record the nonce only after the HMAC verifies, so forged requests
  // cannot burn a legitimate relay nonce.
  if (nonceKey) {
    // B-12: 32k cap, retention aligned to the 60s signature window;
    // when full, sweep expired then evict oldest instead of rejecting
    // legitimate relay traffic into the shared bucket.
    if (RELAY_NONCES.size >= 32768) {
      for (const [k, until] of RELAY_NONCES) if (until <= Date.now()) RELAY_NONCES.delete(k);
      while (RELAY_NONCES.size >= 32768)
        RELAY_NONCES.delete(RELAY_NONCES.keys().next().value);
    }
    if (RELAY_NONCES.has(nonceKey)) return null;
    RELAY_NONCES.set(nonceKey, Number(ts) * 1000 + 61000);
  }
  return ip;
}
async function relayAuthAccount(request) {
  try {
    const text = await readBoundedText(request.clone(), 16384);
    const body = JSON.parse(text || "{}");
    let account = String(body?.email || body?.phone || "").trim().toLowerCase();
    if (account.includes("@")) { // B3-14 group +tag variants for limiting
      const [local, domain] = account.split("@");
      account = local.split("+")[0] + "@" + domain;
    }
    return account && account.length <= 254 ? "account:" + account : null;
  } catch (_) {
    return null;
  }
}
async function allowRequest(request, env, scope, limit, identityOverride = null) {
  // Soft per-isolate limiter. This intentionally avoids Workers KV so rate
  // limiting cannot consume the account's daily KV operation allowance.
  // Sliding two-window estimate; relayed (Vercel fallback) traffic gets a
  // much larger shared bucket so many no-VPN users behind one egress IP do
  // not false-429 each other, unless a signed relay header identifies the
  // original client, in which case the normal per-user limit applies.
  let address = identityOverride ||
    request.headers.get("CF-Connecting-IP") || "unknown";
  let effectiveLimit = limit;
  if (!identityOverride && isRelayedRequest(request)) {
    const signedIp = await signedRelayClientIp(request, env);
    if (signedIp) {
      address = signedIp;
    } else if (!env?.RELAY_SIGNING_SECRET?.trim()) {
      effectiveLimit = limit * 25;
    }
    // With a signing secret configured, unsigned relay claims keep the
    // direct per-IP limit: spoofing the relay UA gains nothing.
  }
  // B3-23: no digest on the hot path for IP identities; hash only
  // account/admin identities.
  let id = String(address).slice(0, 64);
  if (id.startsWith("account:") || id.startsWith("admin:")) {
    const digest = await crypto.subtle.digest(
      "SHA-256", new TextEncoder().encode(address));
    id = bytesToBase64Url(new Uint8Array(digest)).slice(0, 22);
  }
  const now = Date.now();
  const bucket = Math.floor(now / 60000);
  const fraction = (now % 60000) / 60000;

  const key = scope + ":" + id + ":" + bucket;
  if (SOFT_RATE_LIMITS.size > 4096) {
    let scanned = 0;
    for (const [candidate, value] of SOFT_RATE_LIMITS.entries()) {
      if (!value || value.expiresAt <= now) SOFT_RATE_LIMITS.delete(candidate);
      if (++scanned >= 512) break;
    }
    // B3-23: shed new keys rather than evicting unexpired buckets.
    if (SOFT_RATE_LIMITS.size >= 8192 && !SOFT_RATE_LIMITS.has(key)) return false;
  }

  const previous = SOFT_RATE_LIMITS.get(scope + ":" + id + ":" + (bucket - 1));
  const current = SOFT_RATE_LIMITS.get(key);
  const estimate = (previous?.count || 0) * (1 - fraction) + (current?.count || 0);
  if (estimate >= effectiveLimit) return false;

  // B-13: Workers Rate Limiting only when a tier exactly matches the
  // scope limit (a larger tier silently loosened it), and check it
  // before incrementing the local bucket so an RL reject does not
  // also burn local budget.
  const tier = {30: env?.RL_30, 60: env?.RL_60, 90: env?.RL_90,
    120: env?.RL_120, 180: env?.RL_180, 360: env?.RL_360,
    900: env?.RL_900}[effectiveLimit];
  if (tier && typeof tier.limit === 'function') {
    try {
      const {success} = await tier.limit({key: scope + ':' + id});
      if (!success) return false;
    } catch { /* binding unavailable: per-isolate limit still applied */ }
  }
  SOFT_RATE_LIMITS.set(key, {
    count: (current?.count || 0) + 1,
    expiresAt: now + 2 * 60 * 1000,
  });
  return true;
}

function compareMatches(a, b) {
  const aTime = Date.parse(String(a.kickoff_at || ""));
  const bTime = Date.parse(String(b.kickoff_at || ""));
  if (Number.isFinite(aTime) && Number.isFinite(bTime) && aTime !== bTime) {
    return aTime - bTime;
  }
  return Number(a.sort_order || 0) - Number(b.sort_order || 0);
}

function compareLinks(a, b) {
  const health = healthRank(a.health_status) - healthRank(b.health_status);
  if (health !== 0) return health;
  const format = formatRank(a) - formatRank(b);
  if (format !== 0) return format;
  return Number(a.priority || 100) - Number(b.priority || 100);
}

function healthRank(value) {
  switch (String(value || "unknown")) {
    case "healthy": return 0;
    case "unknown": return 1;
    case "slow": return 2;
    default: return 3;
  }
}

function formatRank(link) {
  const type = String(link.stream_type || "auto").toLowerCase();
  const url = String(link.stream_url || "").toLowerCase();
  if (type === "hls" || type === "m3u8" || url.includes(".m3u8")) return 0;
  if (type === "dash" || type === "mpd" || url.includes(".mpd")) return 1;
  if (type === "mp4" || url.includes(".mp4")) return 2;
  if (type === "auto") return 3;
  if (type === "flv" || url.includes(".flv")) return 4;
  return 5;
}

function corsHeaders() {
  return {
    "Access-Control-Allow-Origin": "*",
    "Access-Control-Allow-Methods": "GET,HEAD,POST,OPTIONS",
    "Access-Control-Allow-Headers": "Authorization, Content-Type, apikey, Range, Cache-Control, If-None-Match",
    "Access-Control-Expose-Headers": "Content-Length, Content-Range, Accept-Ranges, ETag",
    "X-Content-Type-Options": "nosniff",
    "Referrer-Policy": "no-referrer",
  };
}

function json(data, status = 200, extraHeaders = {}) {
  return new Response(JSON.stringify(data), {
    status,
    headers: {
      "Content-Type": "application/json",
      "Cache-Control": "no-store", // B3-50 errors/unknown routes
      ...corsHeaders(),
      ...extraHeaders,
    },
  });
}

// S2: weak ETag + If-None-Match 304 for already-public metadata, so
// revalidation after max-age/s-maxage expiry costs headers, not the full
// catalogue body (bandwidth saving; never applies to no-store/live data).
async function etagFor(text) {
  const digest = await crypto.subtle.digest(
    "SHA-256", new TextEncoder().encode(text));
  const hex = [...new Uint8Array(digest)]
    .map((byte) => byte.toString(16).padStart(2, "0")).join("");
  return 'W/"' + hex.slice(0, 32) + '"';
}

async function etagForBytes(bytes) {
  const digest = await crypto.subtle.digest("SHA-256", bytes);
  const hex = [...new Uint8Array(digest)]
    .map((byte) => byte.toString(16).padStart(2, "0")).join("");
  return 'W/"' + hex.slice(0, 32) + '"';
}

function ifNoneMatchHits(request, etag) {
  const header = request?.headers.get("If-None-Match");
  if (!header) return false;
  return header.split(",").some((candidate) => {
    const value = candidate.trim();
    return value === "*" || value === etag ||
      value.replace(/^W\//, "") === etag.replace(/^W\//, "");
  });
}

async function publicJson(request, data, extraHeaders = {}) {
  const cacheControl = extraHeaders["Cache-Control"] || "";
  if (!cacheControl.includes("public")) return json(data, 200, extraHeaders);
  // generated_at/updated_at change per fill; exclude them so unchanged
  // catalogues actually revalidate as 304.
  const { generated_at: _ignored, updated_at: _ignoredUpdated, ...stable } =
    data && typeof data === "object" ? data : { value: data };
  const etag = await etagFor(JSON.stringify(stable));
  const headers = { ...extraHeaders, ETag: etag };
  if (ifNoneMatchHits(request, etag)) {
    return new Response(null, {
      status: 304,
      headers: { ...corsHeaders(), ...headers },
    });
  }
  return json(data, 200, headers);
}
