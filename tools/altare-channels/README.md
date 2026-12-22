# altare-channels (operator tool, Q3-35)

Single-file Cloudflare Worker (`index.js`), deployed manually by the
owner (no wrangler config in repo; deploy via Cloudflare dashboard /
`wrangler deploy index.js` with the account's own config). Referenced
by deploy-web trigger paths because the web bundle links it. Do not
delete without checking the live Worker routes first.

Owner: repo owner. Deploy: manual Cloudflare dashboard/`wrangler deploy index.js`; no CI deploy, no drift SHA endpoint (Q-1 registry in docs/QUALITY_GATES.md).
