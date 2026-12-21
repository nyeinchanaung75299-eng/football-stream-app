// W-58: config-parity and shell-completeness tests for web surfaces that
// previously had zero tests (web-entry config, admin shell, operator /
// network check pages, channel-logo HEAD, CORS origin parity). Behaviour
// tests for the workers themselves live in test_web_workers.mjs.
import assert from "node:assert/strict";
import { existsSync, readFileSync } from "node:fs";
import test from "node:test";

const read = path => readFileSync(new URL("../" + path, import.meta.url), "utf8");
const readJson = path => JSON.parse(read(path));

test("W3-1/W3-5 web-entry redirects admin off Vercel, viewer deep-links", () => {
  const config = readJson("vercel/web-entry/vercel.json");
  for (const rule of config.rewrites) {
    assert.ok(rule.destination.startsWith(
      "https://nyeinchanaung75299-eng.github.io/"),
      "web-entry must only rewrite to the Pages origin");
    assert.ok(!rule.destination.includes("/admin/"),
      "admin bundle must not consume Vercel bandwidth (W3-1)");
  }
  assert.ok(config.redirects.some(r => r.source === "/admin/:path*"));
  assert.ok(config.rewrites.some(r => r.source === "/:path([^.]*)"),
    "root viewer deep links must boot the shell (W3-5)");
});

test("W-58 web-entry keeps security headers incl. admin frame denial", () => {
  const config = readJson("vercel/web-entry/vercel.json");
  const all = JSON.stringify(config.headers);
  assert.ok(all.includes("X-Content-Type-Options"));
  assert.ok(all.includes("Referrer-Policy"));
  const adminHeaders = config.headers.filter(h => h.source.includes("admin"));
  assert.ok(adminHeaders.some(h =>
    h.headers.some(x => x.key === "X-Frame-Options" && x.value === "DENY")),
    "admin entry must deny framing");
});

test("W-46 admin web platform is complete in the repo", () => {
  for (const file of [
    "admin_app/web/index.html",
    "admin_app/web/manifest.json",
    "admin_app/web/flutter_bootstrap.js",
    "admin_app/web/favicon.png",
    "admin_app/web/icons/Icon-192.png",
    "admin_app/web/icons/Icon-512.png",
  ]) {
    assert.ok(existsSync(new URL("../" + file, import.meta.url)), file + " missing");
  }
  const index = read("admin_app/web/index.html");
  assert.ok(index.includes('nca-startup-shell'), 'custom admin shell marker lost');
  assert.ok(index.includes('flutter_bootstrap.js'));
  const manifest = readJson("admin_app/web/manifest.json");
  for (const icon of manifest.icons) {
    assert.ok(existsSync(new URL("../admin_app/web/" + icon.src, import.meta.url)),
      "manifest icon missing on disk: " + icon.src);
  }
});

test("W-58 viewer manifest icons exist on disk", () => {
  const manifest = readJson("user_app/web/manifest.json");
  assert.ok(manifest.icons.length >= 2, "viewer needs 192+512 icons");
  for (const icon of manifest.icons) {
    assert.ok(existsSync(new URL("../user_app/web/" + icon.src, import.meta.url)),
      "manifest icon missing on disk: " + icon.src);
  }
});

test("W-58 operator/network check pages are inert shells", () => {
  for (const [file, title] of [
    ["tools/operator-check/index.html", /Operator/],
    ["user_app/web/network-check.html", /Network/],
  ]) {
    const html = read(file);
    assert.ok(title.test(html), file);
    assert.ok(!/\beval\s*\(|document\.write\s*\(/.test(html), file);
  }
});

test("W-58 channel-logo handles HEAD without a body", () => {
  const source = read("vercel/network-backup/api/channel-logo.js");
  assert.ok(source.includes('export async function HEAD'));
  assert.ok(source.includes("request.method === 'HEAD' ? null"));
});

test("W-26/W-58 credentialed CORS origins cover web entrypoints", () => {
  const proxy = read("vercel/network-backup/api/proxy.js");
  for (const origin of [
    "https://nyeinchanaung75299-eng.github.io",
    "https://nca25-web.vercel.app",
    "https://nca.nyeinchanaung.us.ci",
  ]) {
    assert.ok(proxy.includes(origin), "relay CORS allowlist missing " + origin);
  }
});

test("W3-31/W3-38 admin noindex, unused viewer icons removed", () => {
  assert.ok(read("admin_app/web/index.html").includes('name="robots" content="noindex'));
  for (const gone of ["user_app/web/favicon.png", "user_app/web/favicon.svg"]) {
    assert.ok(!existsSync(new URL("../" + gone, import.meta.url)), gone);
  }
  const manifest = readJson("user_app/web/manifest.json");
  assert.equal(manifest.display, "standalone");
});

test("W3-1/W3-16 stamped assets + hashed CanvasKit are immutable", () => {
  const config = readJson("vercel/web-entry/vercel.json");
  const all = JSON.stringify(config.headers);
  assert.ok(all.includes("max-age=31536000, s-maxage=31536000, immutable"),
    "stamped assets must not re-download through Vercel on repeat visits");
  assert.ok(config.headers.some(h => h.source.includes("canvaskit-:build")),
    "hashed CanvasKit dir needs immutable headers");
  assert.ok(config.rewrites.some(r => r.source === "/lite" &&
    r.destination.endsWith("/lite.html")), "lite schedule rewrite missing");
  const stamp = read("scripts/stamp_flutter_web_cache.py");
  assert.ok(stamp.includes('canvaskit-{version}'), "stamp must rename engine dir");
  assert.ok(read("user_app/web/flutter_bootstrap.js").includes("canvasKitBaseUrl"));
  assert.ok(read("admin_app/web/flutter_bootstrap.js").includes("canvasKitBaseUrl"));
});

test("#10 three-layer CSS, external deferred player/shell, ClearKey gate", () => {
  const html = read("user_app/web/index.html");
  assert.equal((html.match(/<style/g) || []).length, 1,
    "only the critical shell layer stays inline");
  assert.ok(html.length < 30000,
    "index.html must stay small; player CSS is external (W3-7)");
  assert.ok(html.includes(
    '<link rel="preload" href="player.css" as="style"'));
  assert.ok(html.includes(
    '<noscript><link rel="stylesheet" href="player.css"></noscript>'));
  const css = read("user_app/web/player.css");
  assert.ok(css.includes("#football-player-overlay.open"),
    "full player layer must live in player.css");
  assert.ok(html.includes('<script src="shell.js" defer></script>'),
    "analytics/PWA deferred");
  assert.ok(!html.includes("posthog.init"), "no inline analytics");
  assert.ok(html.includes('<script src="player.js" defer></script>'));
  const player = read("user_app/web/player.js");
  assert.ok(player.includes("!licenseUrl&&inlineValid"),
    "inline ClearKey must be ignored when a license URL exists");
  assert.ok(player.includes("scrubInlineClearKey"),
    "W3-11: inline pairs scrubbed off source objects on arrival");
  const config = readJson("vercel/web-entry/vercel.json");
  assert.ok(config.headers.some(h => h.source.includes("js|css") &&
    JSON.stringify(h).includes("immutable")),
    "player.css?v=<stamp> needs immutable headers (W3-1)");
  assert.ok(player.includes("football-player-shortcuts"), "B30 ? help missing");
});

test("B27/F95/F96/F99/F100 PWA install, lite, OG, banner/kill-switch", () => {
  const html = read("user_app/web/index.html");
  const shell = read("user_app/web/shell.js");
  for (const marker of ["beforeinstallprompt", "ncaDisabledSources",
      "announcement"]) {
    assert.ok(shell.includes(marker), marker + " missing from shell.js");
  }
  for (const marker of ["og:image", "twitter:card", "lite.html"]) {
    assert.ok(html.includes(marker), marker + " missing from shell");
  }
  const manifest = readJson("user_app/web/manifest.json");
  assert.ok(manifest.icons.some(i => i.sizes === "192x192"));
  assert.ok(manifest.icons.some(i => i.sizes === "512x512"));
  const lite = read("user_app/web/lite.html");
  assert.ok(!lite.includes("canvaskit") && !lite.includes("flutter"),
    "lite page must stay CanvasKit-free");
  assert.ok(lite.indexOf("football-api.nyeinchanaung.us.ci") <
    lite.indexOf("nca25-live-relay.vercel.app"),
    "lite must try Cloudflare before the Vercel relay");
});

test("W3-17/C4 admin frame: no srcdoc, no embedded key on web", () => {
  const frame = read("admin_app/lib/widgets/channel_playback_frame_web.dart");
  assert.ok(!frame.includes(".srcdoc"), "srcdoc must be gone");
  assert.ok(frame.includes("createObjectURL"));
  assert.ok(frame.includes("event.origin!=web.window.location.origin"),
    "W3-17: frame messages must check origin, not just source window");
  const doc = read("admin_app/lib/services/channel_playback_document.dart");
  assert.ok(doc.includes("embedConfig"));
  assert.ok(doc.includes("nca-probe-config"));
});
