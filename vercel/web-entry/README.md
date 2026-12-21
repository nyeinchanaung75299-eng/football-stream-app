# NCA web entry

A static Vercel CDN entry for the existing Viewer and Admin builds on GitHub Pages.

Production entrypoints:

- Viewer: https://nca25-web.vercel.app/
- Admin: https://nca25-web.vercel.app/admin/ (308/307-redirects to the
  Cloudflare mirror; W3-1 — the admin bundle is no longer proxied through
  Vercel free-plan bandwidth for its tiny user count)
The phone connects to this Vercel origin for viewer HTML, Flutter
JavaScript, local CanvasKit/WASM, fonts and player assets. Vercel fetches
the fixed public Pages origin server-side; it never accepts a
caller-supplied destination.

The `/football-stream-app/` prefix is preserved so Flutter base URLs, cache
stamps, same-origin mirrors and release metadata keep working. Root and
extensionless viewer deep links (root and prefixed) boot the viewer shell
with 200 (W3-5). Cache policy (W-37/W3-6/W3-16): HTML/JSON `s-maxage=60` +
stale-while-revalidate and never immutable; build-stamped `?v=` *asset*
files (js/wasm/font/image only, incl. the external deferred `player.js`)
immutable for a year in browser and CDN, so repeat visits cost zero
Vercel bandwidth (W3-1); the stamp step renames `canvaskit/` to
`canvaskit-<build>/` and the bootstrap points `canvasKitBaseUrl` there,
so engine files are build-addressed and immutable too instead of an
unstamped mixed-version risk. Unstamped vendor/fonts/icons keep a day +
at most a day of SWR. `/lite` serves the CanvasKit-free schedule page
(Cloudflare first, relay only as no-VPN fallback). The viewer bundle
itself stays on this entry: redirecting it to GitHub Pages/Cloudflare
would break the no-VPN path this entry exists for. Security headers are set on all routes;
admin paths (exact and nested) are `frame-ancestors 'none'`.

There are no Functions, runtime dependencies, database credentials or Admin
sessions in this project. Source API and video routing remain in the existing
app build and `nca25-live-relay` project. Static delivery still consumes Vercel
request/transfer quotas. New Pages releases appear through the same entry after
normal cache revalidation; this project requires no Flutter rebuild.

Validation on 2026-11-15: fresh Chromium contexts with the original GitHub
Pages hostname and owned Cloudflare API hosts blocked reached the Viewer first
frame in 3382 ms and the Admin login first frame in 2921 ms. Both loaded HTML,
bootstrap, compiled main bundle, local CanvasKit/WASM and fonts with HTTP 200
and no browser errors. Root and Admin shortcuts resolved successfully. These
are controlled connection measurements, not physical phone timings or a check
of authenticated Admin mutations.

Before W-37 a normal asset GET returned `Cache-Control: max-age=600` with
`x-vercel-cache: MISS`. Verify `x-vercel-cache: HIT` and the new headers
after the next deploy of this project.
Physical phone VPN-off startup must be confirmed separately.
