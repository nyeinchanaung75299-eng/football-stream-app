// Relay helpers extracted from proxy.js (giant-file ratchet): shared
// constants, CORS, rate limiting, routing and health probe. Underscore
// prefix: bundled with the proxy function, not a Vercel route itself.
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
function allowRelay(key, limit, emptyIp = false) {
  const now = Date.now();
  const bucket = Math.floor(now / 60000);
  // W3-13/A7: an empty client IP (platform header absent) used to fail
  // open with no limit at all. Route it to one shared, generously scaled
  // bucket instead: bounded abuse without punishing a carrier NAT that
  // legitimately shares an address. Never evict unexpired buckets to
  // make room (that resets limits) - shed new keys instead.
  // W2-2: emptiness is an explicit flag from the caller, never sniffed
  // from the key text: the IPv6 unspecified address "::" contains the
  // same "::" shape and was misread as empty, inflating its limit x8.
  if (emptyIp) {
    // #76: credentialed surfaces get a much smaller shared bucket:
    // an absent platform IP is rare, and auth/admin abuse must not
    // inherit the generous public multiplier.
    limit *= /^relay-(auth|admin|backend)/.test(key) ? 2 : 8;
  }
  const id = key + ":" + bucket;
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
  const ip = clientIp(request);
  return allowRelay("relay-cheap:" + (ip || "noip"), 240, !ip);
}
// W2-3: per-token limiter keys let a flood of random token prefixes
// fill the bounded Map and shed legitimate new viewers. Shard tokens
// into a fixed number of buckets per IP: Map growth per IP is capped,
// a real token only ever shares its generous bucket with the small
// fraction of tokens hashing to the same shard.
function tokenShard(tokenPrefix, shards = 64) {
  let hash = 0;
  for (let i = 0; i < tokenPrefix.length; i++)
    hash = (hash * 31 + tokenPrefix.charCodeAt(i)) >>> 0;
  return hash % shards;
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

function retryAfterSeconds() {
  return String(60 - (Math.floor(Date.now() / 1000) % 60));
}
function failure(message, status, kind, request, extra = {}) {
  // W-28/W-34: failures follow the same CORS policy as successes and
  // rate-limit responses tell clients when to retry.
  const headers = kind && request ? corsFor(kind, request) : cors;
  return Response.json({ error: message }, { status, headers: {
    ...headers, "X-Content-Type-Options": "nosniff", ...extra } });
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
  // W-16: probe the production entries users actually hit (Vercel
  // web-entry + lite, the Cloudflare admin mirror the web-entry
  // redirects to), not only the Pages origins behind them. HEAD keeps
  // the probe header-only; the relay itself is reported as self
  // instead of spending a second function invocation probing itself.
  const targets = [
    ["viewer-web", "https://nyeinchanaung75299-eng.github.io/football-stream-app/", "HEAD"],
    ["web-entry", "https://nca25-web.vercel.app/", "HEAD"],
    ["lite", "https://nca25-web.vercel.app/lite", "HEAD"],
    ["admin-web", "https://nca.nyeinchanaung.us.ci/football-stream-app/admin/", "HEAD"],
    ["viewer-api", "https://football-api.nyeinchanaung.us.ci/health", "GET"],
  ];
  const results = await Promise.all(targets.map(async ([service, target, method]) => {
    const start = Date.now();
    try {
      const response = await fetch(target, { method, signal: AbortSignal.timeout(6000), redirect: "follow" });
      await response.body?.cancel();
      return { service, reachable: response.status < 500, http: response.status, ms: Date.now() - start };
    } catch (_) { return { service, reachable: false, error: "Connection timed out or failed." }; }
  }));
  results.push({ service: "vercel-relay", reachable: true, http: 200,
    ms: 0, self: true });
  // These probes do not inspect ChatGPT plugin credentials or account access.
  return Response.json({ results, scope: "service-reachability-via-vercel" },
    { headers: { ...cors, "Cache-Control": "public, max-age=30, stale-while-revalidate=60",
      "Vercel-CDN-Cache-Control": "public, s-maxage=60, stale-while-revalidate=120" } });
}


export { publicOrigin, backendOrigin, cors, functionNames, credentialedOrigins, corsFor, clientIp, allowRelay, allowCheap, tokenShard, relayMediaByteCap, mediaByteBudget, retryAfterSeconds, failure, rateLimited, countedBody, routeKind, serviceHealth };
