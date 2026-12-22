// W3-2: query-string cache busting must not fork the Vercel CDN cache key
// or invoke the relay function. This edge middleware runs before the
// function: a public cacheable GET/HEAD carrying a non-allowlisted query
// parameter - or an allowlisted parameter with a junk value such as
// ?v=<random> or ?fresh=<random>, which forks the cache key just as well -
// is 308-redirected to the canonical URL, which then hits the CDN cache.
// Legit values pass through untouched: fresh=1, date=YYYY-MM-DD,
// days=1..31, logo id=<uuid>/team=<digits>/url=<legacy>
// and v=<24-64 hex content hash>, highlights action/offset/query/entry_id/
// refresh (B3-06, same bounds as the relay/worker) and source-catalogue
// limit/offset pagination. No upstream or function work is spent on
// junk-query floods; only the cheap edge check runs.
// W3-2 (improvements): legit-shaped variants must not fork the cache key
// either. Rules now mirror the Worker/proxy canonicalisation exactly:
// date is a real calendar date in the Worker's -2..+7 day window (else
// the Worker collapses it to today), days is one of the guide sizes the
// Worker honours (else it uses the 8-day default), and highlights action
// is a real action. Stripping here therefore returns the identical
// upstream result from one canonical cache entry. Search-shaped values
// (query/entry_id/logo url) are inherently per-request and stay bounded.
// W3-2 round 2: default-valued params (tv date=today/days=8, highlights
// action=catalog/offset=0) and parameter order also forked the key, so
// they canonicalise away / sort. Repository paging params are NOT
// stripped at their defaults: their presence selects the paging RPC.
// Bounds now match the Worker exactly (offset<=15000, limit 1..200);
// the old 5000/500 caps silently truncated legit paging / let through
// values the Worker 400s. Repository date is any real calendar date,
// not the tv-guide -2..+7 window.
function validGuideDate(value) {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(value)) return false;
  const parsed = new Date(value + "T00:00:00Z");
  if (Number.isNaN(parsed.getTime()) ||
      parsed.toISOString().slice(0, 10) !== value) return false;
  const today = new Date(new Date().toISOString().slice(0, 10) + "T00:00:00Z");
  const offsetDays = Math.round((parsed - today) / 86400000);
  return offsetDays >= -2 && offsetDays <= 7;
}
const valueRules = {
  fresh: (value) => value === "1",
  date: validGuideDate,
  days: (value) => ["1", "3", "7", "8"].includes(value),
  id: (value) => /^[0-9a-fA-F-]{36}$/.test(value),
  team: (value) => /^\d{1,12}$/.test(value),
  // Legacy ?url= logos are host-allowlisted and rate-limited in the
  // function; the value itself is the cache identity, so it stays.
  url: () => true,
  v: (value) => /^[a-f0-9]{24,64}$/.test(value),
  // B3-06 highlights params, bounded exactly as in proxy.js/worker.
  action: (value) => ["catalog", "details"].includes(value),
  offset: (value) => /^\d{1,5}$/.test(value) && Number(value) <= 15000,
  limit: (value) => /^\d{1,3}$/.test(value) && Number(value) >= 1 &&
    Number(value) <= 200,
  query: (value) => value.length <= 80,
  entry_id: (value) => value.length <= 128,
  refresh: (value) => value === "1",
};
// B3-06: per-route allowlists. A parameter that is legitimate on one
// route (limit/offset on repository paging, date/days on tv-schedule)
// must not fork the CDN cache key on routes that ignore it.
const highlightsParams = new Set(["action", "offset", "query", "entry_id", "refresh"]);
const logoParams = new Set(["id", "team", "url", "v"]);

function allowedParams(pathname) {
  if (pathname === "/api/channel-logo") return logoParams;
  // W-6: the team branch ignores ?v= entirely, so it must not fork the
  // cache key there; only channel-logos (id) may carry a version.
  if (/^\/team-logos\//.test(pathname)) return new Set();
  if (/^\/channel-logos\//.test(pathname)) return new Set(["v"]);
  if (pathname === "/service-health" || pathname === "/app-config") return new Set();
  if (pathname === "/highlights") return highlightsParams;
  if (pathname === "/tv-schedule") return new Set(["fresh", "date", "days"]);
  if (pathname === "/sources/repository/matches")
    return new Set(["fresh", "date", "limit", "offset"]);
  // /health, /matches, /channels, /backend-health, other source
  // catalogues: only fresh=1 is meaningful.
  return new Set(["fresh"]);
}

// W-1: a direct /api/proxy?route=... request used to bypass every
// canonicalisation below and fork the CDN cache key with junk params.
// Redirect it (308 keeps method/body, incl. the ClearKey POST) to the
// canonical path, where the rewrites + this middleware take over.
// Unknown routes are refused at the edge instead of spending a
// function invocation on the proxy's own 404.
const directRoutePattern = new RegExp(
  "^(?:health|matches|channels|tv-schedule|highlights|backend-health|" +
  "app-config|reports|service-health" +
  "|matches/[A-Za-z0-9_-]+/streams|channels/[A-Za-z0-9_-]+/streams" +
  "|team-logos/\\d{1,12}|channel-logos/[0-9a-fA-F-]{36}" +
  "|sources/(?:soco|yyzb|fawa|cola|arena|repository)/(?:matches|streams)" +
  "|admin/stream-detect(?:-browser)?" +
  "|admin/functions/[a-z-]+" +
  "|p/[A-Za-z0-9_-]+(?:/[^\\s]*)?" +
  "|auth/v1/(?:token|signup|otp|verify|recover|resend|logout|user|health|settings|callback)" +
  "|rest/v1/[A-Za-z0-9_]+(?:/[^\\s]*)?" +
  "|functions/v1/[a-z-]+" +
  "|storage/v1/object(?:/[^\\s]*)?)$");
function redirectCacheControl() {
  // W2-7: a cached canonicalisation redirect must not survive the UTC
  // date change it may depend on (tv date=today stripping): cap the
  // lifetime at the next UTC midnight, and at one hour.
  const now = new Date();
  const midnight = Date.UTC(now.getUTCFullYear(), now.getUTCMonth(),
    now.getUTCDate() + 1);
  const seconds = Math.max(1,
    Math.min(3600, Math.floor((midnight - now.getTime()) / 1000)));
  return "public, max-age=" + seconds;
}
function directProxyRedirect(request, url) {
  if (request.method === "OPTIONS") return; // preflight: no cache key
  const routes = url.searchParams.getAll("route");
  const route = routes.length === 1
    ? routes[0].replace(/^\/+/, "") : "";
  const segments = route.split("/");
  const safe = route && !route.includes("\\") &&
    segments.every((segment) => {
      try {
        const decoded = decodeURIComponent(segment);
        return decoded && decoded !== "." && decoded !== ".." &&
          !decoded.includes("/") && !/[\u0000-\u001f\u007f]/.test(decoded);
      } catch { return false; }
    });
  if (!safe || !directRoutePattern.test(route)) {
    return new Response(JSON.stringify({ error: "Not found." }),
      { status: 404, headers: { "Content-Type": "application/json",
        "Cache-Control": "no-store",
        "X-Content-Type-Options": "nosniff" } });
  }
  const target = new URL(url.href);
  target.pathname = "/" + segments
    .map((segment) => encodeURIComponent(decodeURIComponent(segment)))
    .join("/");
  target.searchParams.delete("route");
  for (const name of ["ncaPath", "ncaId", "ncaSource", "ncaAction",
    "ncaFunction"]) target.searchParams.delete(name);
  const cacheable = ["GET", "HEAD"].includes(request.method);
  return new Response(null, { status: 308, headers: {
    Location: target.href,
    "Cache-Control": cacheable ? redirectCacheControl() : "no-store" } });
}

export default function middleware(request) {
  const url = new URL(request.url);
  if (url.pathname === "/api/proxy") return directProxyRedirect(request, url);
  if (!["GET", "HEAD"].includes(request.method)) return;
  if (!url.search) return;
  const allowed = allowedParams(url.pathname);
  const today = new Date().toISOString().slice(0, 10);
  let changed = false;
  // W-6: logo identity params are mutually exclusive in the function
  // (team > id > url; v only beside id). Extra identity params only
  // fork the CDN cache key, so keep the winning one and strip the rest.
  if (url.pathname === "/api/channel-logo") {
    const keep = url.searchParams.has("team") ? new Set(["team"])
      : url.searchParams.has("id") ? new Set(["id", "v"])
      : url.searchParams.has("url") ? new Set(["url"]) : new Set();
    for (const name of [...new Set(url.searchParams.keys())]) {
      if (!keep.has(name)) { url.searchParams.delete(name); changed = true; }
    }
  }
  for (const name of [...new Set(url.searchParams.keys())]) {
    const values = url.searchParams.getAll(name);
    // Repository paging accepts any real date; tv-guide only -2..+7.
    const rule = name === "date" &&
        url.pathname === "/sources/repository/matches"
      ? (value) => /^\d{4}-\d{2}-\d{2}$/.test(value) &&
          !Number.isNaN(Date.parse(value)) &&
          new Date(value + "T00:00:00Z").toISOString().slice(0, 10) === value
      : valueRules[name];
    // W-13: a duplicated param keeps its first value (the proxy/Worker
    // first-wins reading) instead of being deleted outright, which
    // silently turned ?fresh=1&fresh=1 into a cached response.
    if (!allowed.has(name) || !rule?.(values[0])) {
      url.searchParams.delete(name);
      changed = true;
      continue;
    }
    if (values.length !== 1) changed = true;
    // Canonical spellings share one cache entry: offset=007 -> offset=7,
    // query case/space variants collapse like the Worker normalizes.
    let canonical = values[0];
    if (name === "offset" || name === "limit" || name === "days")
      canonical = String(Number(values[0]));
    if (name === "query")
      canonical = values[0].trim().replace(/\s+/g, " ").toLowerCase();
    if (name === "action" && ![ "catalog", "details"].includes(values[0]))
      canonical = "catalog";
    // Default-valued params return the identical upstream result.
    if (url.pathname === "/tv-schedule" &&
        ((name === "date" && values[0] === today) ||
         (name === "days" && values[0] === "8"))) canonical = "";
    if (url.pathname === "/highlights" &&
        ((name === "action" && values[0] === "catalog") ||
         (name === "offset" && Number(values[0]) === 0) ||
         (name === "entry_id" &&
          url.searchParams.get("action") !== "details"))) canonical = "";
    if (canonical !== values[0] || values.length !== 1) {
      if (canonical) url.searchParams.set(name, canonical);
      else url.searchParams.delete(name);
      changed = true;
    }
  }
  // Parameter order and encoding spelling must not fork the cache key
  // either (W-13: query=a%20b vs query=a+b). Compare the raw query
  // with the one canonical serialisation and redirect on any drift.
  const entries = [...url.searchParams.entries()]
    .sort(([a], [b]) => a < b ? -1 : a > b ? 1 : 0);
  const canonicalSearch = new URLSearchParams(entries).toString();
  if (url.search !== (canonicalSearch ? "?" + canonicalSearch : ""))
    changed = true;
  if (!changed) return;
  url.search = canonicalSearch;
  return new Response(null, { status: 308, headers: {
    Location: url.href, "Cache-Control": redirectCacheControl() } });
}

export const config = {
  matcher: [
    "/health",
    "/matches",
    "/channels",
    "/tv-schedule",
    "/highlights",
    "/backend-health",
    "/service-health",
    "/app-config",
    "/sources/:source/matches",
    "/api/channel-logo",
    "/api/proxy",
    "/team-logos/:path*",
    "/channel-logos/:path*",
  ],
};
