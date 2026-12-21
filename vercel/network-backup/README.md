# NCA network backup

Production URL: https://nca25-live-relay.vercel.app

The production project is `nca25/nca25-live-relay`. This directory is the
reviewable source copy. Deploy with Node.js 24 using the included configuration.
Git auto-deployment requires the new Vercel account's GitHub Login Connection;
until that is connected, publish the reviewed files with the Vercel API.
No service-role key, playback secret, or OAuth credential belongs in this project.

The proxy forwards fixed public API/source routes and authenticated Admin
functions to the Cloudflare Worker, and Supabase Auth/Data/Storage endpoints
directly to Supabase (the Worker relay returned 502 from Vercel). JWTs,
publishable keys, methods, request bodies, and REST count headers are
preserved. Original Supabase authentication, Admin checks, and RLS remain
the authority. Public storage-object downloads redirect to Supabase instead
of streaming through Vercel (W3-14).

Quota hardening (W3-2/W3-3/W3-13/W3-14): `middleware.js` 308-redirects
junk-query public GETs — including legit-shaped variants the Worker
would collapse anyway (non-guide `days`, out-of-window `date`, unknown
highlights `action`) — to the canonical URL at the edge so they hit the
CDN cache instead of invoking the function; cheap pre-route responses
(root/404/OPTIONS/405/401) share a per-IP soft cap inside the function,
and an absent client IP falls into a shared bounded bucket instead of
failing open. Media (`/p/`) and storage bodies are byte-capped
(128MB/64MB) with a 30s idle bound and an absolute deadline below the
180s platform ceiling, so a slow trickle cannot hold a function.
#76: `/p/` also has an aggregate byte budget (192MB/min per
token+IP, refused pre-fetch once exhausted) and empty-IP
credentialed buckets use a x2 multiplier instead of the public x8.
Default-valued params and parameter order canonicalise too
(W3-2 round 2, middleware + proxy mirror).
These are per-isolate soft limits only — the hard limit is a Vercel
Firewall/WAF rate rule on this project (dashboard, owner action):
rate-limit by IP on `/matches`, `/channels`, `/highlights`,
`/service-health`, `/api/*` and OPTIONS/404 floods, tuned above
carrier-NAT sharing. Request URLs, passwords, JWTs, stream keys, and response bodies
are never logged. Protected manifest/media URLs stay on the Vercel origin.

`/service-health` checks public service reachability from Vercel. It does not
verify Google Drive accounts, PostHog event delivery, or ChatGPT plugin OAuth.
Google Drive is not configured as an integration in the NCA application.

Metadata requests are bounded; media streams keep running after headers arrive.
Hobby function duration and transfer quotas still apply. Continuous FLV has a
180-second function connection ceiling; the web player reconnects a Vercel
FLV line at ~165s before the ceiling (W3-14). HLS/DASH use separate short
requests.
Supabase WebSocket Realtime is not relayed by this HTTP proxy. Viewer metadata
continues to refresh by polling when the selected backend is Vercel.

ATOM mobile data with VPN off verified health, matches, stream API, DASH manifest
(HTTP 200) and a media sample (HTTP 206) on 2026-10-08 before app integration.

Viewer events resolve links through this relay only after a user requests them.
Protected video uses one Vercel URL per real line, including manifest children;
no alias copies appear in the line chooser. Channels use their normal route by
default and can opt into the relay for a single play attempt through the channel
menu. Catalogs, logos and EPG retain their independent metadata transport.
The relay uses its own `NCA-Relay/1.0` User-Agent for upstream requests instead of
forwarding client fingerprints that Browser Integrity Check rejects.
