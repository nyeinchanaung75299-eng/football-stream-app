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
  const proxy = read("vercel/network-backup/api/proxy.js") +
    read("vercel/network-backup/api/_relay_helpers.js");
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
  // W-7: player assets are lazy-loaded on first Watch/prewarm.
  assert.ok(!html.includes('rel="preload" href="player.css"'),
    "browse-only visits must not download player.css");
  assert.ok(html.includes('id="nca-player-loader"'));
  assert.ok(html.includes("css.href = 'player.css'"));
  assert.ok(html.includes("script.src = 'player.js'"));
  const css = read("user_app/web/player.css");
  assert.ok(css.includes("#football-player-overlay.open"),
    "full player layer must live in player.css");
  assert.ok(html.includes('<script src="shell.js" defer></script>'),
    "analytics/PWA deferred");
  assert.ok(!html.includes("posthog.init"), "no inline analytics");
  assert.ok(!html.includes('<script src="player.js"'),
    "player.js must not load on cold browse-only visits (W-7)");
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
      "kill_switches", "/app-config"]) {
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
    lite.indexOf("football-api.nyeinchanaung.ccwu.cc") &&
    lite.indexOf("football-api.nyeinchanaung.ccwu.cc") <
    lite.indexOf("nca25-live-relay.vercel.app"),
    "lite must try both Cloudflare hosts before the Vercel relay (W-4)");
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

test("W-3/W-9/W2-31 web-entry mic, root HTML cache, CSP, share URL", () => {
  const config = readJson("vercel/web-entry/vercel.json");
  const all = JSON.stringify(config.headers);
  assert.ok(all.includes("microphone=(self)"),
    "voice search mic must be allowed on the Vercel entry");
  assert.ok(!all.includes("microphone=()"));
  for (const source of ["/", "/football-stream-app", "/:path([^.]*)"]) {
    const rule = config.headers.find(h => h.source === source);
    assert.ok(rule?.headers.some(h => h.key === "Cache-Control" &&
      h.value.includes("s-maxage=60")), source + " HTML cache rule missing");
  }
  assert.ok(all.includes("object-src 'none'") &&
    all.includes("base-uri 'self'") &&
    all.includes("worker-src 'self' blob:") &&
    all.includes("manifest-src 'self'"));
  const html = read("user_app/web/index.html");
  assert.ok(!html.includes('rel="canonical"') &&
    !html.includes('property="og:url"'),
    "each entry self-identifies for shares (W2-31)");
  assert.ok(html.includes("prefers-color-scheme:dark"),
    "dark loading shell (W-15)");
  assert.ok(html.includes('role="dialog" aria-modal="true"'),
    "player overlay is a modal dialog (W2-6)");
});

test("W-15/W-17/W2-24 admin i18n, dead CSS/docs, safe-area", () => {
  const admin = read("admin_app/web/index.html");
  assert.ok((admin.match(/burmese/g) || []).length >= 8,
    "admin warn paths must be Burmese-aware");
  assert.ok(!admin.includes("warn('Still loading"));
  const css = read("user_app/web/player.css");
  for (const dead of [".nca-transport", "football-line-chip-format",
      "football-line-chip-mark"])
    assert.ok(!css.includes(dead), dead + " is dead CSS (W-17)");
  assert.ok(css.includes("env(safe-area-inset-bottom)") &&
    css.includes('"Noto Sans Myanmar"'));
  for (const doc of ["docs/PARTIAL_WEB.md", "docs/REMAIN_WEB_BACKEND.md"])
    assert.ok(read(doc).includes("Archived (2026-12-22)"), doc);
  const lite = read("user_app/web/lite.html");
  assert.ok(lite.includes("(Yangon)"), "lite times labelled Yangon");
  const net = read("user_app/web/network-check.html");
  assert.ok(net.includes("cache:'no-store'") && net.includes("$Number$") &&
    net.includes("cancelRequested)throw"));
});

// W2-31 behaviour tests without a jsdom dependency: run shell.js in a
// vm with a minimal DOM stub (same approach as test_web_player.mjs).
import vm from "node:vm";

function shellHarness({ fetchImpl, hostname } = {}) {
  const handlers = new Map();
  const timers = [];
  const storage = new Map();
  class El {
    constructor(tag = "div") {
      this.tagName = tag.toUpperCase(); this.children = [];
      this.id = ""; this.className = ""; this.textContent = "";
      this.listeners = new Map();
    }
    append(...kids) { this.children.push(...kids); }
    appendChild(kid) { this.children.push(kid); return kid; }
    remove() { this.removed = true; }
    setAttribute() {}
    addEventListener(type, fn) {
      this.listeners.set(type, [...(this.listeners.get(type) || []), fn]);
    }
  }
  const body = new El("body");
  const document = {
    body,
    head: new El("head"),
    createElement: tag => new El(tag),
    getElementById: id => body.children.find(el => el.id === id) || null,
  };
  const recognitions = [];
  class Recognition {
    constructor() { recognitions.push(this); }
    start() {}
    abort() { this.aborted = true; }
  }
  const window = {
    isSecureContext: true,
    webkitSpeechRecognition: Recognition,
    ncaShellBurmese: true,
    location: { hostname: hostname || "example.github.io" },
    addEventListener(type, fn) {
      handlers.set(type, [...(handlers.get(type) || []), fn]);
    },
    dispatchEvent() { return true; },
    requestIdleCallback(fn) { timers.push(fn); },
  };
  window.window = window;
  Object.assign(window, {
    document,
    navigator: { language: "my" },
    localStorage: {
      getItem: key => storage.get(key) ?? null,
      setItem: (key, value) => storage.set(key, String(value)),
      removeItem: key => storage.delete(key),
    },
    fetch: fetchImpl || (async () => ({ ok: false })),
    CustomEvent: class { constructor(type, init) { this.type = type; this.detail = init?.detail; } },
    AbortController,
    setTimeout(fn) { timers.push(fn); return timers.length; },
    clearTimeout() {},
    console,
  });
  const context = vm.createContext(window);
  vm.runInContext(read("user_app/web/shell.js"), context);
  return {
    window, body, recognitions, storage,
    fire(type, event = {}) {
      for (const fn of handlers.get(type) || []) fn(event);
    },
    runTimers() { for (const fn of timers.splice(0)) fn(); },
  };
}

test("W-8/W-5 install bar after first frame; app-config banner/kill-switch", async () => {
  const h = shellHarness({
    fetchImpl: async url => {
      assert.ok(String(url).endsWith("/app-config"));
      return { ok: true, json: async () => ({
        kill_switches: { soco: { disabled: true }, cola: { disabled: false } },
        banner: { id: "b1", message_my: "သတိပေးချက်", dismissible: true },
      }) };
    },
  });
  h.fire("flutter-first-frame");
  h.runTimers(); // idle loadStatus
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(h.window.ncaDisabledSources.join(","), "soco");
  assert.ok(h.body.children.some(el => el.id === "nca-banner"));
  // Prompt arrives after first frame: bar shows at once, once only.
  h.fire("beforeinstallprompt", { preventDefault() {} });
  h.fire("beforeinstallprompt", { preventDefault() {} });
  assert.equal(h.body.children.filter(el => el.id === "nca-install").length, 1);
});

test("W-5 relay app-config fallback only on the Vercel entry", async () => {
  const seen = [];
  const h = shellHarness({
    hostname: "nca25-web.vercel.app",
    fetchImpl: async url => {
      seen.push(String(url));
      if (String(url).includes("nca25-live-relay"))
        return { ok: true, json: async () => ({
          kill_switches: { soco: { disabled: true } }, banner: null }) };
      return { ok: false };
    },
  });
  h.fire("flutter-first-frame");
  h.runTimers();
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(seen.length, 3, "both Cloudflare hosts, then relay");
  assert.ok(seen[2].startsWith("https://nca25-live-relay.vercel.app/"));
  assert.equal(h.window.ncaDisabledSources.join(","), "soco");
  // Non-Vercel entry: relay is never called (no quota spend).
  const seen2 = [];
  const h2 = shellHarness({
    fetchImpl: async url => { seen2.push(String(url)); return { ok: false }; },
  });
  h2.fire("flutter-first-frame");
  h2.runTimers();
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(seen2.length, 2);
  assert.ok(!seen2.some(u => u.includes("vercel.app")));
});

test("W2-19/W2-20 voice second call settles first; opt-out clears queue", async () => {
  const h = shellHarness();
  const first = h.window.ncaVoiceSearch("en-US");
  const second = h.window.ncaVoiceSearch("en-US");
  assert.equal(JSON.parse(await first).error, "aborted");
  // Late onend from the first session must not orphan the second.
  h.recognitions[0].onend?.();
  const third = h.window.ncaVoiceSearch("en-US");
  assert.equal(JSON.parse(await second).error, "aborted");
  h.recognitions[2].onresult({ results: [[{ transcript: "Arsenal" }]] });
  assert.equal(JSON.parse(await third).alternatives.join(","), "Arsenal");

  const captured = [];
  h.window.ncaCaptureAnalytics("queued_event", "{}");
  h.window.ncaSetAnalyticsOptOut(true);
  h.window.posthog.__loaded = true;
  h.window.posthog.capture = name => captured.push(name);
  h.window.ncaSetAnalyticsOptOut(false);
  h.runTimers(); // flush attempt: the opted-out queue is gone
  assert.deepEqual(captured, []);
  h.window.ncaCaptureAnalytics("live_event", "{}");
  assert.deepEqual(captured, ["live_event"]);
});
