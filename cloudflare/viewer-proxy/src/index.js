const viewerOrigin = "https://nyeinchanaung75299-eng.github.io";
const viewerBasePath = "/football-stream-app/";

function notFound() {
  return new Response("Not found.", { status: 404,
    headers: { "cache-control": "no-store", "Access-Control-Allow-Origin": "*" } });
}

export default {
  async fetch(request, env) {
    // Static mirror only: no writes, no credential forwarding.
    if (request.method === "OPTIONS") {
      return new Response(null, { status: 204, headers: {
        "Access-Control-Allow-Origin": "*",
        "Access-Control-Allow-Methods": "GET, HEAD, OPTIONS",
        "Access-Control-Allow-Headers": "Accept, Range, If-None-Match, If-Modified-Since",
        "Access-Control-Max-Age": "86400",
        "Cache-Control": "public, max-age=86400",
      } });
    }
    if (!["GET", "HEAD"].includes(request.method)) {
      return new Response("Method not allowed.", {
        status: 405,
        headers: { "content-type": "text/plain; charset=utf-8",
          "cache-control": "no-store", Allow: "GET, HEAD, OPTIONS" },
      });
    }
    const incoming = new URL(request.url);
    // Q-1: deployed-SHA health for drift-check (stamp --var BUILD_SHA
    // at deploy; null until the owner redeploys with the var).
    if (incoming.pathname === "/health") {
      return Response.json({ ok: true, service: "nca-viewer-proxy",
        sha: env?.BUILD_SHA || null, now: new Date().toISOString() },
        { headers: { "cache-control": "no-store",
          "Access-Control-Allow-Origin": "*" } });
    }
    // W-41: normalise before the prefix check so encoded traversal
    // (%2e%2e, %2f, backslashes) cannot slip past a literal ".." test.
    let decoded;
    try { decoded = decodeURIComponent(incoming.pathname); } catch { return notFound(); }
    if (decoded.includes("\\") || decoded.split("/").includes("..")) return notFound();
    let path = decoded;
    if (path === "/") {
      path = viewerBasePath;
    } else if (!path.startsWith(viewerBasePath)) {
      path = "/football-stream-app" + (path.startsWith("/") ? path : "/" + path);
    }
    // W-47: deep links boot the correct shell (admin routes must not get
    // the viewer shell); real files (with an extension) pass through.
    // B3-17: bare /admin (and /football-stream-app/admin) is the admin shell.
    if (path === viewerBasePath + "admin") path = viewerBasePath + "admin/";
    const isAdmin = path.startsWith(viewerBasePath + "admin/");
    const lastSegment = path.split("/").pop() || "";
    let shellPath = null;
    if (path.endsWith("/") || path.endsWith(".html")) shellPath = path;
    else if (!lastSegment.includes(".")) {
      shellPath = isAdmin ? viewerBasePath + "admin/index.html" : viewerBasePath + "index.html";
    }

    const origin = new URL(viewerOrigin);
    origin.pathname = shellPath || path;
    // W-40: preserve the build stamp on every asset (bootstrap, main,
    // vendor), not just HTML, so a deploy never mixes old/new bundles.
    // All other query params are stripped (no cache pollution).
    const version = incoming.searchParams.get("v");
    // B2-11: build stamp only on static assets (never HTML/JSON/shell),
    // short stamp charset; arbitrary ?v= cannot fork the edge cache.
    const stampable = /\.(?:js|css|wasm|png|jpe?g|webp|gif|svg|woff2?|ttf|otf)$/i.test(path);
    const stamped = Boolean(stampable && version &&
      /^[A-Za-z0-9._-]{1,32}$/.test(version));
    if (stamped) origin.search = "?v=" + version;

    const isHtml = Boolean(shellPath);
    const isJson = path.endsWith(".json");
    const isServiceWorker = path.endsWith("service_worker.js");
    const ttl = isServiceWorker ? 0 : isHtml || isJson ? 60 : stamped ? 2592000 : 86400;

    const forwardHeaders = { Accept: (request.headers.get("Accept") || "*/*").slice(0, 256) };
    // B2-12: Range requests bypass the shared edge cache (a cached 206
    // must never answer a full GET); conditional headers still forward.
    const hasRange = request.headers.has("Range");
    for (const name of ["Range", "If-None-Match", "If-Modified-Since", "If-Range"]) {
      if (request.headers.has(name)) forwardHeaders[name] = request.headers.get(name);
    }

    try {
      // W-41: follow redirects only within the Pages origin.
      let target = origin.toString();
      let upstream;
      for (let hop = 0; ; hop++) {
        upstream = await fetch(target, {
          signal: AbortSignal.timeout(10000), // B3-17 origin deadline
          method: request.method,
          headers: forwardHeaders,
          redirect: "manual",
          cf: hasRange ? { cacheEverything: false,
            cacheTtlByStatus: { "200-299": 0, "300-399": 0, "400-499": 0, "500-599": 0 } } : {
            cacheEverything: true,
            cacheTtl: ttl,
            // Never cache errors: a 404 asset may appear in the next deploy.
            cacheTtlByStatus: { "200-299": ttl, "300-399": 0, "400-499": 0, "500-599": 0 },
          },
        });
        if (!(upstream.status >= 300 && upstream.status < 400) || hop >= 3) break;
        const location = upstream.headers.get("Location");
        if (!location) break;
        const next = new URL(location, target);
        if (next.origin !== viewerOrigin) {
          await upstream.body?.cancel();
          return new Response("Upstream redirect refused.", { status: 502,
            headers: { "cache-control": "no-store", "Access-Control-Allow-Origin": "*" } });
        }
        await upstream.body?.cancel();
        target = next.toString();
      }
      const headers = new Headers(upstream.headers);
      // B2-35: never leak an upstream redirect Location; a redirect we
      // did not follow (hop limit / no Location) is a no-store 502.
      if (upstream.status >= 300 && upstream.status < 400) {
        await upstream.body?.cancel().catch(() => {});
        return new Response("Upstream redirect refused.", { status: 502,
          headers: { "cache-control": "no-store", "Access-Control-Allow-Origin": "*" } });
      }
      headers.delete("Location");
      headers.delete("Set-Cookie");
      headers.set("Access-Control-Allow-Origin", "*");
      headers.set("Access-Control-Expose-Headers", "Content-Range, Accept-Ranges, Content-Length, ETag");
      headers.set("X-NCA-Viewer-Mirror", "cloudflare");
      headers.set("X-Content-Type-Options", "nosniff");
      headers.set("Referrer-Policy", "no-referrer");
      headers.set("X-Frame-Options", isAdmin ? "DENY" : "SAMEORIGIN");
      if (isAdmin) headers.set("Content-Security-Policy", "frame-ancestors 'none'");
      if (upstream.ok) {
        if (isHtml || path.endsWith("service_worker.js")) {
          headers.set("Cache-Control", "no-cache, no-store, must-revalidate");
        } else if (isJson) {
          // Same-origin metadata mirrors must stay fresh (W-40).
          headers.set("Cache-Control", "public, max-age=60, stale-while-revalidate=300, stale-if-error=3600");
        } else if (stamped) {
          headers.set("Cache-Control", "public, max-age=31536000, immutable");
        } else {
          headers.set("Cache-Control", "public, max-age=3600, stale-while-revalidate=86400, stale-if-error=86400");
        }
      } else {
        headers.set("Cache-Control", "no-store");
      }
      if (request.method === "HEAD" || upstream.status === 304) {
        await upstream.body?.cancel().catch(() => {});
        return new Response(null, {
          status: upstream.status, statusText: upstream.statusText, headers,
        });
      }
      return new Response(upstream.body, {
        status: upstream.status,
        statusText: upstream.statusText,
        headers,
      });
    } catch {
      return new Response("NCA Viewer is temporarily unavailable. Please retry.", {
        status: 503,
        headers: {
          "content-type": "text/plain; charset=utf-8",
          "cache-control": "no-store",
        },
      });
    }
  },
};
