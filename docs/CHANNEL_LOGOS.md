# Channel logos (`public/channel-logos/`)

166 logo files (~4.9 MB) live in the source repo on purpose for now
(Quality-32). They are **served by URL**, not just stored:

- The Cloudflare Worker answers `/channel-logos/<uuid>` and the apps
  rewrite legacy `raw.githubusercontent.com/.../main/public/channel-logos/`
  URLs to the Worker route (`repository_logo.dart` in both apps).
- The Vercel no-VPN fallback proxies `/channel-logos/<id>` to the Worker
  (`vercel/network-backup/api/channel-logo.js`) — moving the files must
  not push image traffic onto Vercel (free plan).

Moving them to object storage/CDN is safe only as a coordinated change:
upload every file under the same UUID names, point the Worker route at
the bucket, keep the old paths working until installed apps age out, and
only then delete from git (history will still carry the blobs, so clone
size improves only after a history rewrite — usually not worth it).

Until then: do not rename or delete files here without checking
`repository_logo.dart`, the Worker route, and the Vercel proxy; prefer
small, already-compressed images for new logos.
