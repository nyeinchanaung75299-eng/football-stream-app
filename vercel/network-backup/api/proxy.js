// Use the enabled Cloudflare Worker custom domain. The workers.dev
// subdomain is intentionally disabled and returns Cloudflare 404 pages.
const publicOrigin = "https://football-api.nyeinchanaung.us.ci";
// Vercel reaches Supabase directly. Cloudflare's Supabase relay returned 502
// from Vercel even when the public Viewer API was healthy; do not route Auth
// through that unreachable relay. JWT + anon/publishable key stay client-owned.
const backendOrigin = "https://woggzixprvyjnfjzsglz.supabase.co";
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "GET, HEAD, OPTIONS, POST, PUT, PATCH, DELETE",
  "Access-Control-Allow-Headers": "Accept, Authorization, apikey, Content-Type, Range, Prefer, X-Client-Info, X-Supabase-Api-Version, Accept-Profile, Content-Profile, X-Upsert, Cache-Control, If-Match, If-None-Match",
  "Access-Control-Expose-Headers": "Content-Range, Accept-Ranges, Content-Location, X-Total-Count, Retry-After",
  "Access-Control-Max-Age": "86400",
  "Cache-Control": "no-store",
};
const functionNames = "football-fixtures|stream-health|soco-links|source-match-list|channel-source-sync|system-monitor|telegram-connect|viewer-notify|auto-match-channels";
// Browser origins allowed to use credentialed backend/admin routes through
// this relay. Native apps send no Origin and are unaffected; public GET
// catalogue routes keep wildcard CORS (public data, no credentials).
const credentialedOrigins = new Set([
  "https://nyeinchanaung75299-eng.github.io",
  // W-26: the no-VPN web entries themselves (Vercel web-entry + Cloudflare
  // viewer mirror) must be able to call credentialed admin/backend routes.
  "https://nca25-web.vercel.app",
  "https://nca.nyeinchanaung.us.ci",
]);
function corsFor(kind, request, preflight = false) {
  // W-28: cache preflights for a day so credentialed POSTs do not each
  // cost a function invocation for OPTIONS.
  const extra = preflight ? { "Access-Control-Max-Age": "86400" } : {};
  const methods = kind === "public" ? "GET, HEAD, OPTIONS, POST"
    : kind === "admin" ? "POST, OPTIONS" : cors["Access-Control-Allow-Methods"];
  if (kind === "public") return { ...cors, ...extra, "Access-Control-Allow-Methods": methods };
  const origin = request.headers.get("Origin");
  if (!origin) return cors;
  if (!credentialedOrigins.has(origin)) {
    const { "Access-Control-Allow-Origin": _drop, ...rest } = cors;
    return { ...rest, ...extra, "Access-Control-Allow-Methods": methods, Vary: "Origin" };
  }
  return { ...cors, ...extra, "Access-Control-Allow-Methods": methods, "Access-Control-Allow-Origin": origin, Vary: "Origin" };
}
function clientIp(request) {
  // B3-48: trust only the platform-set x-real-ip. x-forwarded-for can be
  // supplied by the client when the platform header is absent.
  const ip = (request.headers.get("x-real-ip") || "").trim().slice(0, 64);
  return /^[0-9a-fA-F.:]+$/.test(ip) ? ip : "";
}
// Per-isolate soft limits: bound credential stuffing and probe abuse at the
// relay itself, since backend traffic goes direct to Supabase from here.
const relayLimits = new Map();
function allowRelay(key, limit) {
  const now = Date.now();
  const bucket = Math.floor(now / 60000);
  const id = key + ":" + bucket;
  // W3-13/A7: an empty client IP (platform header absent) used to fail
  // open with no limit at all. Route it to one shared, generously scaled
  // bucket instead: bounded abuse without punishing a carrier NAT that
  // legitimately shares an address. Never evict unexpired buckets to
  // make room (that resets limits) - shed new keys instead.
  if (/(^|:)($|:)/.test(key)) {
    key = key.replace(/(^|:)(?=$|:)/, "$1noip");
    // #76: credentialed surfaces get a much smaller shared bucket:
    // an absent platform IP is rare, and auth/admin abuse must not
    // inherit the generous public multiplier.
    limit *= /^relay-(auth|admin|backend)/.test(key) ? 2 : 8;
  }
  if (relayLimits.size > 4096) {
    let scanned = 0;
    for (const [candidate, value] of relayLimits) {
      if (value.expiresAt <= now) relayLimits.delete(candidate);
      if (++scanned >= 512) break;
    }
    if (relayLimits.size >= 8192 && !relayLimits.has(id)) return false;
  }
  const current = relayLimits.get(id);
  if ((current?.count || 0) >= limit) return false;
  relayLimits.delete(id); // refresh LRU position
  relayLimits.set(id, { count: (current?.count || 0) + 1, expiresAt: now + 120000 });
  return true;
}
// W3-3: cheap pre-route responses (root/404/OPTIONS/405/401) still cost a
// function invocation, so they share one per-IP soft cap checked before the
// reply. 240/min is generous for browsers (preflights are day-cached) while
// bounding an unauthenticated OPTIONS/404 flood per isolate; the dashboard
// WAF rule in README.md is the hard limit across isolates (W3-13).
function allowCheap(request) {
  return allowRelay("relay-cheap:" + clientIp(request), 240);
}
// #76 aggregate media byte budget: per-response 128MB cap alone lets one
// token+IP pull 128MB back-to-back through the free relay; bound total /p/
// bytes per token+IP per minute (192MB/min ~= 25Mbps, far above one HD
// viewer). Per-isolate like every relay limit (shared cap = Vercel WAF,
// owner/paid); no extra invocations, no KV.
const relayByteBudgets = new Map();
function relayMediaByteCap() { // ops-tunable, clamped; tests use small caps
  const configured = Number(process.env.RELAY_MEDIA_BYTES_PER_MINUTE);
  return Number.isFinite(configured) && configured > 0
    ? Math.min(1024 * 1024 * 1024, Math.max(1024, Math.floor(configured))) : 192 * 1024 * 1024;
}
function mediaByteBudget(key) {
  const now = Date.now(), id = key + ":" + Math.floor(now / 60000);
  if (relayByteBudgets.size > 4096) {
    let scanned = 0;
    for (const [candidate, value] of relayByteBudgets) {
      if (value.expiresAt <= now) relayByteBudgets.delete(candidate);
      if (++scanned >= 512) break;
    }
    if (relayByteBudgets.size >= 8192 && !relayByteBudgets.has(id)) return null; // shed new, never evict live
  }
  let entry = relayByteBudgets.get(id);
  if (!entry) { entry = { bytes: 0, expiresAt: now + 120000 }; relayByteBudgets.set(id, entry); }
  return entry;
}
let serviceHealthCache = null;
let cryptoModule = null;
let serviceHealthPending = null;

function retryAfterSeconds() {
  return String(60 - (Math.floor(Date.now() / 1000) % 60));
}
function failure(message, status, kind, request, extra = {}) {
  // W-28/W-34: failures follow the same CORS policy as successes and
  // rate-limit responses tell clients when to retry.
  const headers = kind && request ? corsFor(kind, request) : cors;
  return Response.json({ error: message }, { status, headers: { ...headers, ...extra } });
}
function rateLimited(message, kind, request) {
  return failure(message, 429, kind, request, { "Retry-After": retryAfterSeconds() });
}

// Stream-count a body against a cap (B2-15/W-31): chunked or lying
// Content-Length bodies cannot bypass relay bounds. onOverflow lets the
// caller map the abort to a 413 instead of a generic upstream failure.
function countedBody(body, cap, controller, onOverflow, onProgress, onDone,
    onBytes) {
  const reader = body.getReader();
  let size = 0;
  return new ReadableStream({
    async pull(stream) {
      try {
        const { done, value } = await reader.read();
        if (!done) onProgress?.(value.byteLength); // B3-48 idle-progress rearm
        if (done) { onDone?.(); stream.close(); return; }
        size += value.byteLength;
        if (size > cap) { onOverflow?.(); throw new Error("Body exceeds relay cap."); }
        if (onBytes && onBytes(value.byteLength) === false) {
          throw new Error("Aggregate relay byte budget exceeded.");
        }
        stream.enqueue(value);
      } catch (error) {
        controller?.abort();
        await reader.cancel().catch(() => {});
        stream.error(error);
      }
    },
    cancel(reason) {
      onDone?.();
      controller?.abort();
      return reader.cancel(reason).catch(() => {});
    },
  });
}

function routeKind(path) {
  if (["/health", "/matches", "/channels", "/tv-schedule", "/highlights", "/backend-health", "/app-config", "/reports"].includes(path) ||
      /^\/matches\/[A-Za-z0-9_-]+\/streams$/.test(path) ||
      /^\/channels\/[A-Za-z0-9_-]+\/streams$/.test(path) ||
      /^\/team-logos\/\d{1,12}$/.test(path) ||
      /^\/channel-logos\/[0-9a-fA-F-]{36}$/.test(path) ||
      /^\/p\/[A-Za-z0-9_-]+(?:\/.*)?$/.test(path) ||
      /^\/sources\/(soco|yyzb|fawa|cola|arena|repository)\/(matches|streams)$/.test(path)) return "public";
  if (path === "/admin/stream-detect" || path === "/admin/stream-detect-browser") return "admin";
  if (new RegExp("^/admin/functions/(" + functionNames + ")$").test(path)) return "admin";
  // W3-26: only the backend subpaths the clients actually use. Auth is the
  // GoTrue endpoints the SDK calls; storage is object transfer only (no
  // bucket admin); REST stays table/RPC shaped and RLS remains authority.
  if (/^\/auth\/v1\/(token|signup|otp|verify|recover|resend|logout|user|health|settings|callback)$/.test(path) ||
      /^\/storage\/v1\/object(?:\/.*)?$/.test(path) ||
      /^\/rest\/v1\/[A-Za-z0-9_]+(?:\/.*)?$/.test(path) ||
      new RegExp("^/functions/v1/(" + functionNames + ")$").test(path)) return "backend";
  return null;
}

async function serviceHealth() {
  const targets = [
    ["viewer-web", "https://nyeinchanaung75299-eng.github.io/football-stream-app/"],
    ["admin-web", "https://nyeinchanaung75299-eng.github.io/football-stream-app/admin/"],
    ["viewer-api", "https://football-api.nyeinchanaung.us.ci/health"],
  ];
  const results = await Promise.all(targets.map(async ([service, target]) => {
    const start = Date.now();
    try {
      const response = await fetch(target, { signal: AbortSignal.timeout(6000), redirect: "follow" });
      await response.body?.cancel();
      return { service, reachable: response.status < 500, http: response.status, ms: Date.now() - start };
    } catch (_) { return { service, reachable: false, error: "Connection timed out or failed." }; }
  }));
  // These probes do not inspect ChatGPT plugin credentials or account access.
  return Response.json({ results, scope: "service-reachability-via-vercel" },
    { headers: { ...cors, "Cache-Control": "public, max-age=30, stale-while-revalidate=60",
      "Vercel-CDN-Cache-Control": "public, s-maxage=60, stale-while-revalidate=120" } });
}

async function proxy(request) {
  const incoming = new URL(request.url);
  const routes = incoming.searchParams.getAll("route");
  if (routes.length > 1) return failure("Invalid route.", 400);
  let path = routes.length ? "/" + routes[0].replace(/^\/+/, "") : incoming.pathname;
  // B3-01: reject dot segments (raw or percent-encoded) and classify only
  // by the normalized pathname, so /storage/v1/../auth/v1/token cannot be
  // budgeted as storage but executed as auth.
  try {
    for (const segment of path.split("/")) {
      const decoded = decodeURIComponent(segment);
      if (decoded === "." || decoded === ".." || decoded.includes("\\") ||
          decoded.includes("/") || /[\u0000-\u001f\u007f]/.test(decoded)) {
        return failure("Invalid route.", 400);
      }
    }
  } catch { return failure("Invalid route.", 400); }
  path = new URL(path, publicOrigin).pathname;
  incoming.searchParams.delete("route");
  // Vercel includes rewrite captures as query parameters. Keep them in a
  // reserved namespace and strip them so PostgREST does not parse them as
  // table-column filters. Real filters such as id/eq and path/eq stay intact.
  for (const name of ["ncaPath", "ncaId", "ncaSource", "ncaAction", "ncaFunction"]) {
    incoming.searchParams.delete(name);
  }
  if (path === "/" && ["GET", "HEAD"].includes(request.method)) {
    if (!allowCheap(request)) return rateLimited("Too many requests.", "public", request);
    const reply = Response.json({ service: "nca-vercel-network-backup", experimental: false }, { headers: cors });
    return request.method === "HEAD" ? new Response(null, { headers: reply.headers }) : reply;
  }
  if (path === "/service-health") {
    // W3-2/B3-06: no query is meaningful here; junk params must not fork
    // the CDN cache key (middleware redirects them to the canonical URL
    // first). HEAD is headers-only (B3-50); cheap replies share the
    // W3-3 per-IP cap.
    incoming.search = "";
    if (request.method === "OPTIONS") {
      if (!allowCheap(request)) return rateLimited("Too many requests.", "public", request);
      return new Response(null, { status: 204, headers: corsFor("public", request, true) });
    }
    if (!["GET", "HEAD"].includes(request.method)) {
      if (!allowCheap(request)) return rateLimited("Too many requests.", "public", request);
      return failure("Method not allowed.", 405, "public", request);
    }
    if (!allowRelay("service-health:" + clientIp(request), 10)) {
      return rateLimited("Too many requests.", "public", request);
    }
    // W-33: coalesce concurrent misses; cache failures only briefly.
    if (serviceHealthCache && Date.now() - serviceHealthCache.at < serviceHealthCache.ttl) {
      return Response.json(serviceHealthCache.body, { headers: { ...cors,
        "Cache-Control": "public, max-age=30, stale-while-revalidate=60",
        "Vercel-CDN-Cache-Control": "public, s-maxage=60, stale-while-revalidate=120" } });
    }
    serviceHealthPending ??= serviceHealth().then(async (fresh) => {
      const body = await fresh.clone().json().catch(() => null);
      if (body) {
        const anyUp = body.results?.some((r) => r.reachable);
        serviceHealthCache = { at: Date.now(), body, ttl: anyUp ? 60000 : 10000 };
      }
      return fresh;
    }).finally(() => { serviceHealthPending = null; });
    const healthReply = (await serviceHealthPending).clone();
    return request.method === "HEAD"
      ? new Response(null, { headers: healthReply.headers }) : healthReply;
  }
  const kind = routeKind(path);
  if (!kind) {
    if (!allowCheap(request)) return rateLimited("Too many requests.", "public", request);
    return failure("Not found.", 404);
  }
  const corsHeaders = corsFor(kind, request);
  const sourcePost = /^\/sources\/(soco|yyzb|fawa|cola|arena|repository)\/streams$/.test(path);
  // ClearKey DASH players fetch the license with POST (Media3
  // HttpMediaDrmCallback). Without this, no-VPN users on the Vercel
  // fallback get the manifest but the license POST 405s and playback
  // fails. Allow POST only for the exact license path; the Worker
  // still validates the session token and rate-limits per token.
  const clearkeyPost = /^\/p\/[A-Za-z0-9_-]+\/clearkey$/.test(path);
  // B3-52: license HEAD is closed at the Worker; mirror it here so the
  // relay does not spend an invocation forwarding it.
  if (clearkeyPost && request.method === "HEAD") {
    if (!allowCheap(request)) return rateLimited("Too many requests.", kind, request);
    return failure("Method not allowed.", 405, kind, request, { Allow: "GET, POST" });
  }
  const reportPost = path === "/reports";
  const methods = kind === "backend" ? ["GET", "HEAD", "POST", "PUT", "PATCH", "DELETE"] :
    kind === "admin" || sourcePost || reportPost ? ["POST"] :
    clearkeyPost ? ["GET", "POST"] : ["GET", "HEAD"];
  if (request.method === "OPTIONS") {
    // W3-3 cheap cap + B3 scoped preflight: only advertise methods this
    // route actually allows (Access-Control-Request-Method check).
    if (!allowCheap(request)) return rateLimited("Too many requests.", kind, request);
    const wanted = (request.headers.get("Access-Control-Request-Method") || "").toUpperCase();
    if (wanted && !methods.includes(wanted)) return failure("Method not allowed.", 405, kind, request);
    return new Response(null, { status: 204, headers: corsFor(kind, request, true) });
  }
  // W3-26: a browser Origin outside the credentialed allowlist must not be
  // able to execute backend/admin writes through the relay at all (CORS
  // only hides the response; it does not stop the request). Native apps
  // send no Origin and are unaffected.
  if (kind !== "public") {
    const origin = request.headers.get("Origin");
    if (origin && !credentialedOrigins.has(origin)) {
      if (!allowCheap(request)) return rateLimited("Too many requests.", kind, request);
      return failure("Origin not allowed.", 403, kind, request);
    }
  }
  if (!methods.includes(request.method)) {
    if (!allowCheap(request)) return rateLimited("Too many requests.", kind, request);
    return failure("Method not allowed.", 405, kind, request);
  }
  if (kind === "admin" && !/^Bearer \S+$/i.test(request.headers.get("Authorization") || "")) {
    if (!allowCheap(request)) return rateLimited("Too many requests.", kind, request);
    return failure("Admin session is required.", 401, kind, request);
  }
  const ip = clientIp(request);
  const checkedAuth = request.method === "POST" &&
    (/^\/auth\/v1\/(signup|otp|verify|recover|resend)$/.test(path) ||
      (path === "/auth/v1/token" &&
        incoming.searchParams.get("grant_type") !== "refresh_token"));
  const refreshAuth = request.method === "POST" && path === "/auth/v1/token" &&
    incoming.searchParams.get("grant_type") === "refresh_token";
  if (refreshAuth && !allowRelay("relay-refresh:" + ip, 120)) {
    return rateLimited("Too many authentication requests.", kind, request);
  }
  if (checkedAuth && !allowRelay("relay-auth:" + ip + ":" + path, 48)) {
    return rateLimited("Too many authentication requests.", kind, request);
  }
  // Backend-18: bound the whole credentialed surface at the relay, not
  // just auth. Backend/admin traffic goes direct to Supabase from here,
  // bypassing the Worker's relay limits, so mirror generous per-IP caps
  // (carrier NATs share IPs; media /p/ segment traffic is exempt as
  // "public"). Per-isolate soft limits, no extra Vercel invocations.
  if (kind === "admin" && !allowRelay("relay-admin:" + ip, 120)) {
    return rateLimited("Too many admin requests.", kind, request);
  }
  if (kind === "backend" && !checkedAuth) {
    const write = !["GET", "HEAD"].includes(request.method);
    if (!allowRelay("relay-backend-" + (write ? "write" : "read") + ":" + ip,
        write ? 300 : 900)) {
      return rateLimited("Too many backend requests.", kind, request);
    }
  }
  // W3-13: Myanmar carrier NATs share one IP across many legit viewers, so
  // the public catalogue cap is 600/min/IP (CDN cache absorbs most GETs;
  // only misses reach here) and media is keyed per playback token. These
  // per-isolate soft caps bound abuse; a shared WAF limit is the hard cap.
  // B2-04: public routes get per-IP soft limits at the relay itself, so
  // abuse burns a 429 here instead of Vercel+Worker+Supabase work. Media
  // segments are budgeted per token prefix (generous for one viewer).
  if (kind === "public") {
    const freshRequest = incoming.searchParams.get("fresh") === "1" ||
      /(?:^|,)\s*no-cache\b/i.test(request.headers.get("Cache-Control") || "");
    if (freshRequest && !allowRelay("relay-public-fresh:" + ip, 12)) {
      return rateLimited("Too many fresh requests.", kind, request);
    }
    if (path.startsWith("/p/")) {
      const tokenPrefix = path.split("/")[2]?.slice(0, 22) || "";
      if (!allowRelay("relay-media:" + ip + ":" + tokenPrefix, clearkeyPost ? 60 : 900)) {
        return rateLimited("Too many media requests.", kind, request);
      }
      // #76: refuse before spending an upstream fetch when this
      // token+IP already pulled its minute of media bytes.
      if (!clearkeyPost) {
        const budget = mediaByteBudget("relay-bytes:" + (ip || "noip") +
          ":" + tokenPrefix);
        if (!budget || budget.bytes >= relayMediaByteCap()) {
          return rateLimited("Media byte budget reached. Retry shortly.",
            kind, request);
        }
      }
    } else if (!allowRelay("relay-public:" + ip, sourcePost ? 60 : 600)) {
      return rateLimited("Too many requests.", kind, request);
    }
  }
  // W3-14: public storage objects are world-readable at Supabase; redirect
  // the download there instead of streaming the bytes through Vercel
  // bandwidth/function duration. Signed/private objects stay relayed.
  if (kind === "backend" && ["GET", "HEAD"].includes(request.method) &&
      path.startsWith("/storage/v1/object/public/")) {
    const target = new URL(path, backendOrigin);
    target.search = incoming.search;
    return new Response(null, { status: 302, headers: { ...corsHeaders,
      Location: target.href,
      "Cache-Control": "public, max-age=300, stale-while-revalidate=600",
      "Vercel-CDN-Cache-Control": "public, s-maxage=300, stale-while-revalidate=600" } });
  }
  // Bound request bodies at the relay (storage uploads get a larger cap).
  const declaredLength = Number(request.headers.get("Content-Length") || 0);
  const bodyCap = path.startsWith("/storage/v1/") ? 25 * 1024 * 1024
    : kind === "backend" || kind === "admin" ? 2 * 1024 * 1024 : 64 * 1024;
  if (declaredLength > bodyCap) return failure("Request body is too large.", 413, kind, request);

  // W-29/B3-06: allowlist + validate cache-key params on cacheable
  // public routes (incl. highlights/logos); arbitrary values must not
  // bust the CDN cache into Vercel+Worker+Supabase invocations.
  if (kind === "public" && ["GET", "HEAD"].includes(request.method) &&
      (["/health", "/matches", "/channels", "/tv-schedule", "/backend-health", "/highlights", "/app-config"].includes(path) ||
       /^\/sources\/[a-z]+\/matches$/.test(path) ||
       /^\/(team-logos|channel-logos)\//.test(path))) {
    // B3-06 per-route allowlist (mirrors middleware.js): params a route
    // ignores must not fork its CDN cache key.
    const keep = path === "/highlights"
      ? new Set(["action", "offset", "query", "entry_id", "refresh"])
      : /^\/(team-logos|channel-logos)\//.test(path) ? new Set(["v"])
      : path === "/app-config" ? new Set()
      : path === "/tv-schedule" ? new Set(["fresh", "date", "days"])
      : path === "/sources/repository/matches"
        ? new Set(["fresh", "date", "limit", "offset"])
      : new Set(["fresh"]);
    for (const name of [...incoming.searchParams.keys()]) {
      if (!keep.has(name)) incoming.searchParams.delete(name);
    }
    const validDate = (value) => {
      if (!/^\d{4}-\d{2}-\d{2}$/.test(value || "")) return false;
      const parsed = new Date(value + "T00:00:00Z");
      if (Number.isNaN(parsed.getTime()) || parsed.toISOString().slice(0, 10) !== value) return false;
      // Repository paging accepts any real date; tv-guide -2..+7 only.
      if (path === "/sources/repository/matches") return true;
      const ageDays = (Date.now() - parsed) / 86400000;
      return ageDays >= -2 && ageDays <= 7; // Worker window (W3-2)
    };
    if (incoming.searchParams.has("date") && !validDate(incoming.searchParams.get("date"))) incoming.searchParams.delete("date");
    if (incoming.searchParams.has("days")) {
      const days = Number(incoming.searchParams.get("days"));
      if (![1, 3, 7, 8].includes(days)) incoming.searchParams.delete("days");
    }
    if (incoming.searchParams.has("fresh") && incoming.searchParams.get("fresh") !== "1") incoming.searchParams.delete("fresh");
    if (incoming.searchParams.has("refresh") && incoming.searchParams.get("refresh") !== "1") incoming.searchParams.delete("refresh");
    if (incoming.searchParams.has("v") && !/^[a-f0-9]{24,64}$/.test(incoming.searchParams.get("v"))) incoming.searchParams.delete("v");
    for (const name of ["limit", "offset"]) {
      const value = incoming.searchParams.get(name);
      const max = name === "limit" ? 200 : 15000; // Worker bounds (W3-2)
      if (value !== null && (!/^\d{1,5}$/.test(value) || Number(value) > max ||
          (name === "limit" && Number(value) < 1))) incoming.searchParams.delete(name);
    }
    if ((incoming.searchParams.get("query") || "").length > 80) incoming.searchParams.delete("query");
    else if (incoming.searchParams.has("query")) {
      const canonicalQuery = incoming.searchParams.get("query")
        .trim().replace(/\s+/g, " ").toLowerCase();
      if (canonicalQuery) incoming.searchParams.set("query", canonicalQuery);
      else incoming.searchParams.delete("query");
    }
    for (const name of ["limit", "offset", "days"]) {
      if (incoming.searchParams.has(name))
        incoming.searchParams.set(name,
          String(Number(incoming.searchParams.get(name))));
    }
    if ((incoming.searchParams.get("entry_id") || "").length > 128) incoming.searchParams.delete("entry_id");
    if (incoming.searchParams.has("action") && !["catalog", "details"].includes(incoming.searchParams.get("action"))) incoming.searchParams.delete("action");
    // W3-2 round 2: default-valued params canonicalise away (mirrors
    // middleware.js); repository paging presence is meaningful, keep it.
    const sp = incoming.searchParams, drop = (n, v) => { if (sp.get(n) === v) sp.delete(n); };
    if (path === "/tv-schedule") { drop("date", new Date().toISOString().slice(0, 10)); drop("days", "8"); }
    if (path === "/highlights") {
      if (sp.get("action") !== "details") sp.delete("entry_id");
      drop("action", "catalog"); drop("offset", "0");
    }
  }
  const backend = kind === "backend" || path === "/backend-health";
  // Probe the *real* Auth endpoint, not a generic Worker /health success.
  const upstream = new URL(path === "/backend-health" ? "/auth/v1/health" : path, backend ? backendOrigin : publicOrigin);
  if (path !== "/backend-health" && routeKind(upstream.pathname) !== kind) return failure("Not found.", 404);
  upstream.search = incoming.search;
  const headers = new Headers({
    Accept: request.headers.get("Accept") || "*/*",
    // A server relay has its own identity. Forwarding Python/tool/client
    // fingerprints made the owned API reject valid requests with BIC 1010.
    "User-Agent": "NCA-Relay/1.0",
  });
  for (const name of ["Range", "Content-Type", "Authorization", "apikey", "Prefer", "X-Client-Info",
    "X-Supabase-Api-Version", "Accept-Profile", "Content-Profile", "X-Upsert", "If-Match", "If-None-Match",
    "If-Range", "If-Modified-Since", "If-Unmodified-Since"]) {
    if (["Authorization", "apikey"].includes(name) && !backend && kind !== "admin") continue;
    if (request.headers.has(name)) headers.set(name, request.headers.get(name));
  }
  if (backend) {
    // Supabase Auth/REST throttles key on the forwarded client IP; without
    // this every no-VPN user shares Vercel's egress identity upstream too.
    if (ip) headers.set("X-Forwarded-For", ip);
  } else {
    // Identify relayed traffic to the Worker so its rate limiter can use a
    // shared-egress bucket (or, with RELAY_SIGNING_SECRET set on both
    // sides, verify the original client IP and limit per user).
    headers.set("X-NCA-Relay", "vercel");
    const relaySecret = process.env.RELAY_SIGNING_SECRET;
    if (relaySecret && ip) {
      // B3-24: bind signature to method+path+nonce (60s window on the
      // Worker); cache the crypto import across requests.
      cryptoModule ??= import("node:crypto");
      const { createHmac, randomBytes } = await cryptoModule;
      const ts = String(Math.floor(Date.now() / 1000));
      const nonce = randomBytes(12).toString("hex");
      headers.set("X-NCA-Relay-Client-IP", ip);
      headers.set("X-NCA-Relay-Ts", ts);
      headers.set("X-NCA-Relay-Nonce", nonce);
      headers.set("X-NCA-Relay-Signature",
        createHmac("sha256", relaySecret)
          .update(["v2", request.method, path, ip, ts, nonce].join(".")).digest("hex"));
    }
  }
  // JWTs and publishable keys pass through unchanged. The original backend
  // enforces authentication, Admin roles, and RLS; no privileged key is added.
  const controller = new AbortController();
  const signal = AbortSignal.any([request.signal, controller.signal]);
  const passwordSignIn = request.method === "POST" && path === "/auth/v1/token" &&
    incoming.searchParams.get("grant_type") === "password";
  // Supabase Auth may take over 20 seconds to return a password sign-in.
  // Route-specific deadlines: max of the backend budgets (B2-16/B2-42:
  // admin/backend functions may run ~55s server-side, public catalogue
  // 20s, backend reads 30s) and the web budgets (W-30: storage 120s,
  // backend writes/admin 60s). Re-armed as an idle timeout while a
  // JSON/manifest body streams, so slow links are not cut mid-body.
  const timeoutMs = passwordSignIn ? 42000
    : path.endsWith('/channel-source-sync') ? 58000
    : kind === "admin" ? 60000
    : path.startsWith("/storage/v1/") ? 120000
    : path.startsWith("/functions/v1/") ? 55000
    : kind === "backend" && !["GET", "HEAD"].includes(request.method) ? 60000
    : kind === "backend" ? 30000 : 20000;
  let timer = setTimeout(() => controller.abort(), timeoutMs);
  timer.unref?.();
  const armIdleTimer = () => {
    clearTimeout(timer);
    timer = setTimeout(() => controller.abort(), 30000);
    timer.unref?.();
  };
  let bodyOwnsTimer = false;
  let requestTooLarge = false;
  try {
    // W-32: forward HEAD as HEAD; only fall back to GET if upstream
    // refuses HEAD (405/501), cancelling the body after headers.
    let method = request.method;
    const init = { method, headers, signal, redirect: "manual" };
    if (!["GET", "HEAD"].includes(method) && request.body) {
      // W-31/B2-15: count actual bytes; Content-Length alone can be
      // absent (chunked) or lie. Small bodies are buffered with a hard
      // cap (413 before any upstream call); storage uploads stream
      // through the counted body without a buffering delay.
      if (path.startsWith("/storage/v1/")) {
        init.body = countedBody(request.body, bodyCap, controller,
          () => { requestTooLarge = true; }, armIdleTimer);
        init.duplex = "half";
      } else {
        const reader = request.body.getReader();
        const parts = []; let size = 0;
        for (;;) {
          // B3-48: slowloris body reads share the route abort timer.
          const part = await Promise.race([reader.read(),
            new Promise((_, reject) => signal.addEventListener("abort",
              () => reject(new Error("Body read timed out.")), { once: true }))]);
          if (part.done) break;
          size += part.value.byteLength;
          if (size > bodyCap) { await reader.cancel().catch(() => {}); return failure("Request body is too large.", 413, kind, request); }
          parts.push(part.value);
        }
        const body = new Uint8Array(size); let offset = 0;
        for (const part of parts) { body.set(part, offset); offset += part.byteLength; }
        init.body = body;
      }
    }
    // W-35: follow redirects for public GET/HEAD only within the known
    // API origins; anything else stays a 502 rather than an open proxy.
    const redirectOrigins = new Set([publicOrigin, "https://football-api.nyeinchanaung.ccwu.cc", backendOrigin]);
    let target = upstream;
    let response;
    for (let hop = 0; ; hop++) {
      response = await fetch(target, init);
      if (method === "HEAD" && [405, 501].includes(response.status) &&
          !path.startsWith("/p/")) {
        // W3-27: never turn a media HEAD into a full GET transfer. For
        // metadata, a 1-byte Range GET proves existence without bandwidth.
        await response.body?.cancel();
        method = "GET"; init.method = "GET";
        init.headers = new Headers(init.headers);
        init.headers.set("Range", "bytes=0-0");
        response = await fetch(target, init);
        await response.body?.cancel();
        const headHeaders = new Headers(corsHeaders);
        for (const name of ["Content-Type", "ETag", "Last-Modified", "Content-Range"]) {
          if (response.headers.has(name)) headHeaders.set(name, response.headers.get(name));
        }
        return new Response(null, {
          status: response.status === 206 ? 200 : response.status,
          headers: headHeaders });
      }
      if (!(response.status >= 300 && response.status < 400) || backend ||
          !["GET", "HEAD"].includes(request.method) || hop >= 3) break;
      const location = response.headers.get("Location");
      if (!location) break;
      const next = new URL(location, target);
      if (!redirectOrigins.has(next.origin)) break;
      await response.body?.cancel();
      target = next;
    }
    const outputHeaders = new Headers(corsHeaders);
    // Cache only safe public GET metadata. Never cache signed playback
    // manifests/segments, Admin functions, auth, user data or stream URLs.
    const fresh = incoming.searchParams.get('fresh') === '1' ||
      /(?:^|,)\\s*no-cache\\b/i.test(request.headers.get('Cache-Control') || '');
    // B3-25: highlights details carry per-client protected tokens now;
    // only the catalogue is CDN-cacheable.
    const cacheablePath = ["/health", "/backend-health", "/matches", "/channels", "/tv-schedule", "/app-config"].includes(path) ||
      (path === "/highlights" && incoming.searchParams.get("action") !== "details") ||
      path.startsWith('/team-logos/') || path.startsWith('/channel-logos/') ||
      /^\/sources\/[a-z]+\/matches$/.test(path);
    if (kind === "public" && method === "GET" && response.ok && cacheablePath &&
        !fresh && !request.headers.has('Authorization') && !request.headers.has('Cookie')) {
      // W-29/B2-04: stale-while-revalidate/stale-if-error so expiry does
      // not stampede the function; backend per-path freshness preserved
      // (highlights 30s, logos a day, tv-schedule/repository upstream).
      const upstreamCache = response.headers.get("Cache-Control");
      if (path.startsWith('/team-logos/') || path.startsWith('/channel-logos/')) {
        outputHeaders.set('Cache-Control', 'public, max-age=86400, stale-while-revalidate=3600');
      } else if (upstreamCache?.startsWith("public,") &&
          (path === "/tv-schedule" || path === "/sources/repository/matches")) {
        outputHeaders.set("Cache-Control", upstreamCache.includes("stale-while-revalidate")
          ? upstreamCache : upstreamCache + ", stale-while-revalidate=60, stale-if-error=300");
      } else if (path === '/highlights') {
        outputHeaders.set('Cache-Control', 'public, max-age=30, stale-while-revalidate=60, stale-if-error=300');
      } else {
        outputHeaders.set('Cache-Control', 'public, max-age=15, stale-while-revalidate=60, stale-if-error=300');
      }
      const ttl = path === '/channels' ? 30 : path === '/tv-schedule' || path === '/highlights' || path === '/app-config' ? 60 :
        path.startsWith('/team-logos/') || path.startsWith('/channel-logos/') ? 86400 : 15;
      outputHeaders.set('Vercel-CDN-Cache-Control',
        `public, s-maxage=${ttl}, stale-while-revalidate=60, stale-if-error=300`);
    }
    const manifestRewrite = response.body && !backend && path.startsWith('/p/') &&
      /mpegurl|dash\+xml/i.test(response.headers.get("Content-Type") || "") && response.ok;
    for (const name of ["Content-Type", "Content-Range", "Accept-Ranges", "Content-Location", "Retry-After",
      "ETag", "Content-Disposition", "X-Total-Count", "Last-Modified",
      ...(manifestRewrite ? [] : ["Content-Length"])]) {
      if (response.headers.has(name)) outputHeaders.set(name, response.headers.get(name));
    }
    if (response.status >= 300 && response.status < 400) {
      if (!backend) { await response.body?.cancel(); return failure("Unexpected upstream redirect.", 502, kind, request); }
      const location = response.headers.get("Location");
      if (location) {
        const redirect = new URL(location, upstream);
        outputHeaders.set("Location", redirect.origin === backendOrigin ? incoming.origin + redirect.pathname + redirect.search : redirect.href);
      }
    }
    if (request.method === "HEAD" || [204, 304].includes(response.status)) {
      await response.body?.cancel();
      return new Response(null, { status: response.status, headers: outputHeaders });
    }
    const type = response.headers.get("Content-Type") || "";
    if (manifestRewrite) {
      // W-31/W-35: stream-rewrite manifest children from either Cloudflare
      // origin (including JSON-escaped forms and BaseURL text) onto this
      // relay origin, with a byte cap and idle timeout, instead of
      // buffering the whole manifest before the first byte.
      armIdleTimer(); bodyOwnsTimer = true;
      const origins = [publicOrigin, "https://football-api.nyeinchanaung.ccwu.cc"];
      const rewrite = (text) => {
        for (const origin of origins) {
          text = text.replaceAll(origin + "/p/", incoming.origin + "/p/");
          text = text.replaceAll(origin.replaceAll("/", "\\/") + "\\/p\\/",
            incoming.origin.replaceAll("/", "\\/") + "\\/p\\/");
        }
        return text;
      };
      let size = 0; let carry = "";
      const decoder = new TextDecoder(); const encoder = new TextEncoder();
      const rewritten = response.body.pipeThrough(new TransformStream({
        transform(chunk, stream) {
          armIdleTimer();
          size += chunk.byteLength;
          if (size > 2 * 1024 * 1024) { controller.abort(); stream.error(new Error("Metadata response too large")); return; }
          const manifestBudget = mediaByteBudget("relay-bytes:" +
            (ip || "noip") + ":" + (path.split("/")[2]?.slice(0, 22) || ""));
          if (manifestBudget) manifestBudget.bytes += chunk.byteLength;
          const text = carry + decoder.decode(chunk, { stream: true });
          // W3-15/B3-48: emit complete lines; for a single-line MPD with
          // no newline, emit up to the last tag start at least 512 chars
          // before the buffer end, so first byte is not held until the
          // whole manifest has buffered. Cutting at a '<' can never split
          // an origin URL (URLs contain no '<' and the previous tag/text
          // node is complete), unlike a fixed-length tail cut. If no tag
          // boundary exists in a huge buffer, fall back to the bounded
          // 64KB-tail slice so memory stays capped.
          const newline = text.lastIndexOf("\n");
          if (newline >= 0) {
            carry = text.slice(newline + 1);
            stream.enqueue(encoder.encode(rewrite(text.slice(0, newline + 1))));
            return;
          }
          if (text.length > 8192) {
            const boundary = text.lastIndexOf("<", text.length - 512);
            if (boundary > 0) {
              carry = text.slice(boundary);
              stream.enqueue(encoder.encode(rewrite(text.slice(0, boundary))));
              return;
            }
          }
          if (text.length > 262144) {
            carry = text.slice(-65536);
            stream.enqueue(encoder.encode(rewrite(text.slice(0, -65536))));
            return;
          }
          carry = text;
        },
        flush(stream) {
          clearTimeout(timer);
          stream.enqueue(encoder.encode(rewrite(carry + decoder.decode())));
        },
      }));
      return new Response(rewritten, { status: response.status, headers: outputHeaders });
    }
    // W-31/B2-16: cap non-media responses while streaming; media under
    // /p/ and storage downloads stream unbounded by design. Public
    // metadata JSON stays at 2MB, other public bodies 5MB, and
    // authenticated admin/backend bodies 8MB (legitimately larger).
    const isMedia = path.startsWith('/p/') || path.startsWith('/storage/v1/');
    if (!isMedia) outputHeaders.delete("Content-Length"); // B3-48 capping may truncate
    if (response.body && !isMedia) {
      const cap = kind === "public"
        ? (/json/i.test(type) ? 2 * 1024 * 1024 : 5 * 1024 * 1024)
        : 8 * 1024 * 1024;
      const reader = response.body.getReader();
      // W3-15: return headers immediately; the cap is enforced while
      // streaming instead of awaiting the first chunk (metadata TTFB).
      let size = 0;
      bodyOwnsTimer = true;
      armIdleTimer();
      const bounded = new ReadableStream({
        async pull(stream) {
          try {
            const chunk = await reader.read();
            if (chunk.done) { clearTimeout(timer); stream.close(); return; }
            armIdleTimer();
            size += chunk.value.byteLength;
            if (size > cap) throw Error('Metadata response too large');
            stream.enqueue(chunk.value);
          } catch (error) {
            clearTimeout(timer); controller.abort();
            await reader.cancel().catch(() => {});
            stream.error(error);
          }
        },
        cancel(reason) {
          clearTimeout(timer); controller.abort();
          return reader.cancel(reason).catch(() => {});
        },
      });
      return new Response(bounded, { status: response.status, headers: outputHeaders });
    }
    // W3-14: media/storage bodies are byte-capped and idle-bounded while
    // streaming instead of holding a function for the full 180s on a
    // slow trickle. Caps sit far above a real HLS/DASH segment or a
    // 165s FLV reconnect window (~5Mbps = ~103MB); the absolute deadline
    // ends any single media response before the platform ceiling.
    if (response.body) {
      const mediaCap = path.startsWith('/p/') ? 128 * 1024 * 1024
        : 64 * 1024 * 1024;
      bodyOwnsTimer = true;
      armIdleTimer();
      const deadline = setTimeout(() => controller.abort(),
        path.startsWith('/p/') ? 175000 : 120000);
      deadline.unref?.();
      const byteBudget = path.startsWith('/p/')
        ? mediaByteBudget("relay-bytes:" + (ip || "noip") + ":" +
            (path.split("/")[2]?.slice(0, 22) || ""))
        : null;
      const mediaStartedAt = Date.now();
      let mediaBytes = 0;
      const boundedMedia = countedBody(response.body, mediaCap, controller,
        null, (bytes) => {
          armIdleTimer();
          mediaBytes += bytes || 0;
          // W3-14 slow-trickle: <256KB in 45s holds the function, not
          // playing video (manifests exempt above); abort, don't wait 175s.
          if (Date.now() - mediaStartedAt > 45000 && mediaBytes < 256 * 1024) controller.abort();
        }, () => { clearTimeout(timer); clearTimeout(deadline); },
        byteBudget ? (count) => {
          byteBudget.bytes += count;
          return byteBudget.bytes <= relayMediaByteCap();
        } : null);
      return new Response(boundedMedia,
        { status: response.status, headers: outputHeaders });
    }
    clearTimeout(timer);
    return new Response(response.body, { status: response.status, headers: outputHeaders });
  } catch (error) {
    if (requestTooLarge) return failure("Request body is too large.", 413, kind, request);
    console.error("Network backup upstream failure", { category: error?.name || "Error", kind });
    return failure(signal.aborted ? "Upstream timed out or was cancelled." : "Upstream connection failed.",
      signal.aborted ? 504 : 502, kind, request);
  } finally { if (!bodyOwnsTimer) clearTimeout(timer); }
}

export const GET = proxy, HEAD = proxy, OPTIONS = proxy, POST = proxy;
export const PUT = proxy, PATCH = proxy, DELETE = proxy;
