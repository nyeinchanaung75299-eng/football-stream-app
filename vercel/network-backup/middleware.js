// W3-2: query-string cache busting must not fork the Vercel CDN cache key
// or invoke the relay function. This edge middleware runs before the
// function: a public cacheable GET/HEAD carrying a non-allowlisted query
// parameter - or an allowlisted parameter with a junk value such as
// ?v=<random> or ?fresh=<random>, which forks the cache key just as well -
// is 308-redirected to the canonical URL, which then hits the CDN cache.
// Legit values pass through untouched: fresh=1, date=YYYY-MM-DD,
// days=1..31, metadata_only=0/1, logo id=<uuid>/team=<digits>/url=<legacy>
// and v=<24-64 hex content hash>, highlights action/offset/query/entry_id/
// refresh (B3-06, same bounds as the relay/worker) and source-catalogue
// limit/offset pagination. No upstream or function work is spent on
// junk-query floods; only the cheap edge check runs.
const valueRules = {
  fresh: (value) => value === "1",
  date: (value) => /^\d{4}-\d{2}-\d{2}$/.test(value),
  days: (value) => /^(?:[1-9]|[12]\d|3[01])$/.test(value),
  metadata_only: (value) => value === "0" || value === "1",
  id: (value) => /^[0-9a-fA-F-]{36}$/.test(value),
  team: (value) => /^\d{1,12}$/.test(value),
  // Legacy ?url= logos are host-allowlisted and rate-limited in the
  // function; the value itself is the cache identity, so it stays.
  url: () => true,
  v: (value) => /^[a-f0-9]{24,64}$/.test(value),
  // B3-06 highlights params, bounded exactly as in proxy.js/worker.
  action: (value) => /^[a-z_]{1,32}$/.test(value),
  offset: (value) => /^\d{1,5}$/.test(value) && Number(value) <= 15000,
  limit: (value) => /^\d{1,5}$/.test(value) && Number(value) <= 15000,
  query: (value) => value.length <= 80,
  entry_id: (value) => value.length <= 128,
  refresh: (value) => value === "1",
};
const catalogueParams = new Set(["fresh", "date", "days", "metadata_only", "limit", "offset"]);
const highlightsParams = new Set(["action", "offset", "query", "entry_id", "refresh", "metadata_only"]);
const logoParams = new Set(["id", "team", "url", "v"]);

function allowedParams(pathname) {
  if (pathname === "/api/channel-logo") return logoParams;
  if (/^\/(team-logos|channel-logos)\//.test(pathname)) return new Set(["v"]);
  if (pathname === "/service-health") return new Set();
  if (pathname === "/highlights") return highlightsParams;
  return catalogueParams;
}

export default function middleware(request) {
  if (!["GET", "HEAD"].includes(request.method)) return;
  const url = new URL(request.url);
  if (!url.search) return;
  const allowed = allowedParams(url.pathname);
  let changed = false;
  for (const name of [...url.searchParams.keys()]) {
    const values = url.searchParams.getAll(name);
    if (!allowed.has(name) || values.length !== 1 ||
        !valueRules[name]?.(values[0])) {
      url.searchParams.delete(name);
      changed = true;
    }
  }
  if (!changed) return;
  return Response.redirect(url.href, 308);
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
    "/sources/:source/matches",
    "/api/channel-logo",
    "/team-logos/:path*",
    "/channel-logos/:path*",
  ],
};
