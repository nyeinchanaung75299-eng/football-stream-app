// Audit2 B2-44 regression tests for critical backend paths.
// Run: node --test supabase/functions/_shared/audit2_backend.test.mjs
import test from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import {
  LimitedBodyError,
  readLimitedBytes,
  readLimitedJson,
  readRequestJson,
} from "./limited_body.mjs";
import { allowRate, clientIp, _resetRateLimits } from "./rate_limit.mjs";
import { verifyAdminSession, _resetAdminVerifyCache } from "./admin_session.mjs";
import { parseDarkbyteFile, publicSourceUrl } from "./darkbyte_catalog.mjs";
import pagesBackup from "../../../cloudflare/network-backup/_worker.js";

const jsonRequest = (body, headers = {}) => new Request("https://edge.example/", {
  method: "POST",
  headers: { "Content-Type": "application/json", ...headers },
  body,
});

test("B2-09 strict request JSON distinguishes empty/invalid/oversized", async () => {
  await assert.rejects(
    readLimitedJson(jsonRequest("not-json"), { limit: 1024, strict: true }),
    (error) => error instanceof LimitedBodyError && error.status === 400,
  );
  await assert.rejects(
    readLimitedJson(jsonRequest('{"x":"' + "a".repeat(2048) + '"}'),
      { limit: 1024, strict: true }),
    (error) => error instanceof LimitedBodyError && error.status === 413,
  );
  const empty = await readRequestJson(jsonRequest(""), { limit: 1024 });
  assert.deepEqual(empty.body, {});
  const bad = await readRequestJson(jsonRequest("[1,2]"), { limit: 1024 });
  assert.equal(bad.error.status, 400);
});

test("B2-08 bounded reader counts streamed bytes, not declared length", async () => {
  const stream = new ReadableStream({
    start(controller) {
      controller.enqueue(new Uint8Array(600));
      controller.enqueue(new Uint8Array(600));
      controller.close();
    },
  });
  const response = new Response(stream, { headers: { "Content-Length": "10" } });
  await assert.rejects(
    readLimitedBytes(response, { limit: 1024 }),
    (error) => error instanceof LimitedBodyError && error.status === 413,
  );
});

test("B2-01/B2-35 rate limiter uses platform IP only and enforces limit", () => {
  _resetRateLimits();
  const spoofed = new Request("https://edge.example/", {
    headers: { "x-forwarded-for": "1.2.3.4" },
  });
  assert.equal(clientIp(spoofed), "unknown");
  const platform = new Request("https://edge.example/", {
    headers: { "cf-connecting-ip": "5.6.7.8", "x-forwarded-for": "1.2.3.4" },
  });
  assert.equal(clientIp(platform), "5.6.7.8");
  assert.equal(allowRate("test-scope", "ip", 2), true);
  assert.equal(allowRate("test-scope", "ip", 2), true);
  assert.equal(allowRate("test-scope", "ip", 2), false);
  _resetRateLimits();
});

test("B2-05 admin session check uses live-session RPC semantics", async () => {
  _resetAdminVerifyCache();
  const calls = [];
  const fetcher = async (url) => {
    calls.push(String(url));
    return Response.json("admin");
  };
  const payload = Buffer.from(JSON.stringify({
    sub: "11111111-1111-4111-8111-111111111111",
  })).toString("base64url");
  const verified = await verifyAdminSession({
    authorization: "Bearer header." + payload + ".signature",
    base: "https://db.example",
    key: "anon",
    fetcher,
  });
  assert.equal(verified.ok, true);
  assert.equal(verified.actorId, "11111111-1111-4111-8111-111111111111");
  assert.match(calls[0], /check_source_match_admin_session/);

  // B3-47 cache: the success above is cached for this token/base/key,
  // so clear it or the forbidden scenario below would see the cached ok.
  _resetAdminVerifyCache();

  const forbidden = await verifyAdminSession({
    authorization: "Bearer header." + payload + ".signature",
    base: "https://db.example",
    key: "anon",
    fetcher: async () => Response.json("forbidden"),
  });
  assert.equal(forbidden.ok, false);
  assert.equal(forbidden.status, 403);

  const missing = await verifyAdminSession({
    authorization: "", base: "https://db.example", key: "anon", fetcher,
  });
  assert.equal(missing.status, 401);
});

test("B2-21/B2-41 darkbyte validator and encrypted-skip accounting", async () => {
  assert.equal(publicSourceUrl("https://media.example.com:9999/live.m3u8"), null);
  assert.equal(publicSourceUrl("https://intranet/live.m3u8"), null);
  assert.equal(publicSourceUrl("https://host.lan/live.m3u8"), null);
  assert.ok(publicSourceUrl("https://media.example.com:8080/live.m3u8"));

  const stats = {};
  const rows = await parseDarkbyteFile("provider_6/live_events.json", { data: "ciphertext" }, stats);
  assert.deepEqual(rows, []);
  assert.equal(stats.encrypted_skipped, 1);
  assert.deepEqual(stats.encrypted_paths, ["provider_6/live_events.json"]);
});

test("B2-17 Pages backup allows exact ClearKey POST, blocks other POSTs", async () => {
  const seen = [];
  const env = {
    PUBLIC_API: {
      fetch: async (request) => {
        seen.push(request.method + " " + new URL(request.url).pathname);
        return Response.json({ ok: true });
      },
    },
  };
  const license = await pagesBackup.fetch(new Request(
    "https://backup.example/p/token123/clearkey",
    { method: "POST", body: "{}" },
  ), env);
  assert.equal(license.status, 200);
  const blocked = await pagesBackup.fetch(new Request(
    "https://backup.example/matches",
    { method: "POST", body: "{}" },
  ), env);
  assert.equal(blocked.status, 405);
  assert.deepEqual(seen, ["POST /p/token123/clearkey"]);
});

test("B2-30 schema guard and B2-31 cron config migration stay in place", async () => {
  const schema = await readFile(new URL("../../schema.sql", import.meta.url), "utf8");
  assert.match(schema, /B2-30 reapply guard/);
  assert.match(schema, /must not be reapplied after migrations/);

  const migration = await readFile(
    new URL("../../migrations/20261220120000_audit2_backend_cron_config.sql", import.meta.url),
    "utf8",
  );
  assert.match(migration, /nca_private\.backend_config/);
  assert.match(migration, /post_edge_function/);
  assert.doesNotMatch(migration, /woggzixprvyjnfjzsglz/);
});

test("B2-02/B2-03/B2-32 worker fresh, guide and KV guards stay in place", async () => {
  const worker = await readFile(
    new URL("../../../cloudflare/public-api/src/index.js", import.meta.url), "utf8");
  assert.match(worker, /freshBypassAllowed/);
  assert.match(worker, /cacheTtl: ?120|cacheTtl:120/);
  const snapshot = await readFile(
    new URL("../../../cloudflare/public-api/src/soco_snapshot.mjs", import.meta.url), "utf8");
  assert.match(snapshot, /REFRESH_INFLIGHT/);
  assert.match(snapshot, /unchanged:true/);
});
