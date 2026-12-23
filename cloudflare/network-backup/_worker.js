// W-42: route/method/CORS parity with the Vercel relay's public surface,
// so this Cloudflare backup can actually replace it (including ClearKey
// license POST for DASH). Admin/backend credentialed routes stay off this
// candidate; the existing Worker still validates sessions and serves
// media, and its secrets never leave that Worker.
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "GET, HEAD, OPTIONS, POST",
  "Access-Control-Allow-Headers":
    "Accept, Authorization, apikey, Content-Type, Range, If-None-Match, If-Modified-Since, Cache-Control",
  "Access-Control-Expose-Headers": "Content-Range, Accept-Ranges, Content-Length, ETag, Retry-After",
  "Access-Control-Max-Age": "86400",
  "Cache-Control": "no-store",
};

function error(message, status, extra = {}) {
  return Response.json({ error: message }, { status, headers: { ...cors, ...extra } });
}

const publicGet = (path) =>
  ["/health", "/matches", "/channels", "/tv-schedule", "/highlights", "/backend-health", "/app-config"].includes(path) ||
  /^\/(matches|channels)\/[A-Za-z0-9_-]+\/streams$/.test(path) ||
  /^\/sources\/(soco|yyzb|fawa|cola|arena|repository)\/matches$/.test(path) ||
  /^\/team-logos\/\d{1,12}$/.test(path) ||
  /^\/channel-logos\/[0-9a-fA-F-]{36}$/.test(path) ||
  /^\/p\/[A-Za-z0-9_-]+(?:\/.*)?$/.test(path);
const publicPost = (path) =>
  path === "/reports" ||
  /^\/sources\/(soco|yyzb|fawa|cola|arena|repository)\/streams$/.test(path) ||
  // ClearKey license POST (same allowance as the Vercel relay, PR #328).
  /^\/p\/[A-Za-z0-9_-]+\/clearkey$/.test(path);

// Per-isolate soft limit for metadata routes; media segments are exempt.
const hits = new Map();
function allow(key, limit) {
  const now = Date.now();
  const id = key + ":" + Math.floor(now / 60000);
  if (/(^|:)($|:)/.test(key)) key = key.replace(/:($|:)/, ":unknown$1"); // A7 bounded shared bucket, never fail open
  if (hits.size > 4096) {
    let scanned = 0;
    for (const [candidate, value] of hits) {
      if (value.expiresAt <= now) hits.delete(candidate);
      if (++scanned >= 512) break;
    }
    if (hits.size >= 8192 && !hits.has(id)) return false; // shed new, never evict unexpired
  }
  const current = hits.get(id);
  if ((current?.count || 0) >= limit) return false;
  hits.delete(id);
  hits.set(id, { count: (current?.count || 0) + 1, expiresAt: now + 120000 });
  return true;
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    const path = url.pathname;
    if (path === "/" && ["GET", "HEAD"].includes(request.method)) {
      const reply = Response.json({
        service: "nca-network-backup",
        experimental: true,
        tests: ["/health", "/matches", "/channels", "/tv-schedule", "/backend-health"],
      }, { headers: cors });
      return request.method === "HEAD" ? new Response(null, { headers: reply.headers }) : reply;
    }
    // Q-1: local health with this Worker's own BUILD_SHA (drift-check);
    // previously /health proxied public-api, whose SHA says nothing
    // about this surface. /backend-health still probes upstream.
    if (path === "/health" && ["GET", "HEAD"].includes(request.method)) {
      const reply = Response.json({ ok: true, service: "nca-network-backup",
        sha: env.BUILD_SHA || null, now: new Date().toISOString() },
        { headers: cors });
      return request.method === "HEAD" ? new Response(null, { headers: reply.headers }) : reply;
    }
    const isGet = publicGet(path);
    const isPost = publicPost(path);
    if (!isGet && !isPost) return error("Not found.", 404);
    if (request.method === "OPTIONS") return new Response(null, { status: 204, headers: cors });
    const clearkeyPath = /^\/p\/[A-Za-z0-9_-]+\/clearkey$/.test(path);
    const methods = isPost && !isGet ? ["POST"]
      : clearkeyPath ? ["GET", "POST"]  // B3-52 license HEAD closed
      : isPost ? ["GET", "HEAD", "POST"] : ["GET", "HEAD"];
    if (!methods.includes(request.method)) return error("Method not allowed.", 405);
    if (!env.PUBLIC_API) return error("Backup route is not configured.", 503);

    const clearkeyPost = /^\/p\/[A-Za-z0-9_-]+\/clearkey$/.test(path);
    const isMedia = path.startsWith("/p/") && !clearkeyPost;
    if (!isMedia) {
      // Backend tiered limits (60/min POST, 180/min GET) so this backup
      // cannot bypass the main Worker's catalogue limits (no KV writes).
      const ip = (request.headers.get("CF-Connecting-IP") || "").slice(0, 64);
      // B3-18: ClearKey gets its own higher, token-keyed budget so carrier
      // NAT users do not collectively lose DASH playback; source POSTs are
      // keyed by IP+path as well.
      const tokenPrefix = clearkeyPost ? path.split("/")[2].slice(0, 22) : "";
      const limitKey = clearkeyPost ? "backup-clearkey:" + ip + ":" + tokenPrefix
        : request.method === "POST" ? "backup-post:" + ip + ":" + path : "backup:" + ip;
      const limit = clearkeyPost ? 240 : request.method === "POST" ? 120 : 180;
      if (!allow(limitKey, limit)) {
        return error("Too many requests.", 429, { "Retry-After": "60" });
      }
    }

    try {
      let response;
      if (path === "/backend-health") {
        // Probe the Supabase relay host directly; routing it through the
        // public-api service binding would not test what this claims.
        response = await fetch("https://supabase-api.nyeinchanaung.us.ci/health", {
          method: request.method === "HEAD" ? "HEAD" : "GET",
          headers: { Accept: "application/json" },
          signal: AbortSignal.timeout(10000),
        });
      } else if (isMedia) {
        // Preserve the Pages request origin, so protected manifests and
        // media URLs all stay on this route rather than returning to a
        // blocked host. No total timeout on continuous media.
        response = await env.PUBLIC_API.fetch(request);
      } else {
        // B-32: source-streams (Cola upstream 30s) gets 35s; other
        // metadata keeps 20s so a hung catalogue fails fast.
        const timeoutMs = /^\/sources\/(soco|yyzb|fawa|cola|arena|repository)\/streams$/.test(path)
          ? 35000 : 20000;
        const timed = new Request(request, { signal: AbortSignal.timeout(timeoutMs) });
        response = await env.PUBLIC_API.fetch(timed);
      }
      // Guarantee CORS on success too, not just errors/preflight.
      const headers = new Headers(response.headers);
      for (const [name, value] of Object.entries(cors)) {
        if (name !== "Cache-Control" || !headers.has(name)) headers.set(name, value);
      }
      return new Response(request.method === "HEAD" ? null : response.body, {
        status: response.status, statusText: response.statusText, headers,
      });
    } catch (_) {
      return error("The backup route could not reach the API.", 502);
    }
  },
};
