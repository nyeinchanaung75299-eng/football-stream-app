const viewerOrigin = "https://nyeinchanaung75299-eng.github.io";
const viewerBasePath = "/football-stream-app/";

export default {
  async fetch(request) {
    // Static mirror only: no writes, no credential forwarding, no
    // query-string cache pollution (Backend-29).
    if (!["GET", "HEAD"].includes(request.method)) {
      return new Response("Method not allowed.", {
        status: 405,
        headers: { "content-type": "text/plain; charset=utf-8",
          "cache-control": "no-store", Allow: "GET, HEAD" },
      });
    }
    const incoming = new URL(request.url);
    let path = incoming.pathname;
    if (path === "/") {
      path = viewerBasePath;
    } else if (!path.startsWith(viewerBasePath)) {
      path = "/football-stream-app" + (path.startsWith("/") ? path : "/" + path);
    }
    if (path.includes("..")) {
      return new Response("Not found.", { status: 404,
        headers: { "cache-control": "no-store" } });
    }

    const origin = new URL(viewerOrigin);
    origin.pathname = path;
    // Strip query strings for static assets; keep only a cache-busting
    // version parameter on HTML entry points.
    const version = incoming.searchParams.get("v");
    if ((path.endsWith(".html") || path.endsWith("/")) &&
        version && /^[A-Za-z0-9._-]{1,64}$/.test(version)) {
      origin.search = "?v=" + version;
    }

    try {
      const upstream = await fetch(origin.toString(), {
        method: request.method,
        headers: { Accept: request.headers.get("Accept") || "*/*" },
        redirect: "follow",
        cf: {
          cacheEverything: true,
          cacheTtl: path.endsWith(".html") || path.endsWith("/") ? 60 : 3600,
        },
      });
      const headers = new Headers(upstream.headers);
      headers.delete("Set-Cookie");
      headers.set("Access-Control-Allow-Origin", "*");
      headers.set("X-NCA-Viewer-Mirror", "cloudflare");
      headers.set("X-Content-Type-Options", "nosniff");
      headers.set("Referrer-Policy", "no-referrer");
      headers.set("X-Frame-Options", "SAMEORIGIN");
      if (
        path.endsWith(".html") ||
        path.endsWith("/") ||
        path.endsWith("service_worker.js")
      ) {
        headers.set("Cache-Control", "no-cache, no-store, must-revalidate");
      }
      return new Response(request.method === "HEAD" ? null : upstream.body, {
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
