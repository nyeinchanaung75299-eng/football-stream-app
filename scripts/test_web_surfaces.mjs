// W-58: config-parity and shell-completeness tests for web surfaces that
// previously had zero tests (web-entry config, admin shell, operator /
// network check pages, channel-logo HEAD, CORS origin parity). Behaviour
// tests for the workers themselves live in test_web_workers.mjs.
import assert from "node:assert/strict";
import { existsSync, readFileSync } from "node:fs";
import test from "node:test";

const read = path => readFileSync(new URL("../" + path, import.meta.url), "utf8");
const readJson = path => JSON.parse(read(path));

test("W-58 web-entry rewrites admin before the viewer catch-all", () => {
  const config = readJson("vercel/web-entry/vercel.json");
  const sources = config.rewrites.map(rule => rule.source);
  const adminIndex = sources.findIndex(s => s.includes("admin"));
  const catchAll = sources.indexOf("/football-stream-app/:path*");
  assert.ok(adminIndex >= 0 && catchAll > adminIndex,
    "admin rewrite must precede the viewer catch-all or admin boots the viewer");
  for (const rule of config.rewrites) {
    assert.ok(rule.destination.startsWith(
      "https://nyeinchanaung75299-eng.github.io/"),
      "web-entry must only rewrite to the Pages origin");
  }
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
