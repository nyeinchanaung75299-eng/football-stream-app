# Web partials (Audit3 W3-1/2/7/11/13/14/16/17) — partial-web2

> **Archived (2026-12-22) (Q-19):** historical branch notes, merged to main and shipped in later releases; do not read "local only / no push" below as current state.


Base `origin/main` 0416254 (Viewer 9.8.42 / Admin 2.5.60). Local commit
only; no push, no deploy. No new Vercel routes/invocations and no new
Cloudflare KV writes. Most of each item was already done in earlier
batches; this branch closes the code-side remainder found on re-audit
and records honestly what stays partial/blocked.

## Done in this branch (code + tests)

- **W3-7 Inline CSS / parser-blocking** — full player layer moved to
  `user_app/web/player.css`, loaded non-render-blocking (preload swap +
  `<noscript>` fallback); only critical shell/overlay-hidden CSS stays
  inline. `index.html` 58.5KB → 22KB. Stamp script versions and
  minifies `player.css`; size budget counts it; embedded-player fixture
  inlines it. `player.js` was already external + deferred.
  Needs a web build + live/screenshot check before claiming visual
  parity (critical rules are byte-identical copies, cascade order kept).
- **W3-2 Query cache-key forking** — default-valued params
  (tv `date=today`/`days=8`, highlights `action=catalog`/`offset=0`,
  `entry_id` without `action=details`) and parameter order now
  canonicalise at the edge middleware and in the relay mirror. Bounds
  aligned to the Worker (offset ≤15000 was 5000 and truncated legit
  paging; limit 1..200 was 500 and let Worker-400 values through).
  Repository `date` accepts any real calendar date (was wrongly held
  to the tv-guide −2..+7 window). Repository paging defaults are kept:
  their presence selects the paging RPC.
- **W3-13/W3-14 Relay limiter / media bytes** — aggregate `/p/` byte
  budget 192MB/min per token+IP (`RELAY_MEDIA_BYTES_PER_MINUTE`,
  clamped 16MB..2GB): exhaustion 429s before any upstream fetch.
  Keying by token keeps carrier-NAT neighbours on their own sessions
  unaffected. Slow-trickle media (<256KB in 45s, manifests exempt) is
  aborted instead of holding the function to the 175s deadline.
  Per-response caps (128MB `/p/`, 64MB storage) and the public-storage
  redirect were already in place.
- **W3-11 Inline ClearKey** — legacy inline pairs are scrubbed off
  source objects on arrival (open/update) into a private WeakMap and
  read back only at load time when no license URL exists; key material
  no longer sits in player state or chooser rendering.
- **W3-1/W3-16 Asset bandwidth / cache stamp** — `player.css` joins
  `player.js` as a build-stamped, immutable-cached asset at the web
  entry (css added to the asset + immutable header rules), so repeat
  visits download neither through Vercel. CanvasKit rename,
  FontManifest/manifest-icon stamping were already in place.
- **W3-17 Admin playback frame** — parent message listener now also
  requires `event.origin === location.origin` (Blob document inherits
  it), not just the exact frame window. No-srcdoc, postMessage config,
  vendored Shaka + SRI-pinned CDN fallback were already in place.

## Still partial (remainder needs owner/ops/device, not code here)

- **W3-1** — viewer bundle still transits Vercel on cold visit by
  design: redirecting to GitHub Pages/Cloudflare would break the
  no-VPN path this entry exists for. Admin already redirects off
  Vercel. Further saving needs a product decision, not a config edit.
- **W3-11** — inline pair *acceptance* remains for inline-only lines
  (repository/channel lines with no license session). Closing it
  needs that population measured/gone; the Worker list path already
  sends `key_data: null` unless `LEGACY_CLEARKEY_INLINE=1`.
- **W3-13** — limits are still per-isolate soft caps; a truly shared
  limit needs the Vercel WAF rule (dashboard/owner, see relay README)
  or a paid/shared store. Free-plan code cannot do better.
- **W3-14** — FLV still reconnects client-side before the 180s
  ceiling; storage signed/private objects still relay (public ones
  redirect). Aggregate budget is per-isolate, as above.
- **W3-16** — engine-loaded `AssetManifest` remains unstamped
  (Flutter-fixed name); it is small and short-SWR at the web entry.
- **W3-17** — frame keeps `allow-same-origin` (browser EME requires a
  real origin) and native Admin still embeds config (InAppWebView
  `initialData` has no parent frame to message from). The pair comes
  from the admin-authenticated line; there is no license URL for a
  manually configured line.

## Blocked

- None newly blocked. Web visual parity (W3-7) and Dart analyze/test
  for the frame change need CI/device runs outside this local scope.
