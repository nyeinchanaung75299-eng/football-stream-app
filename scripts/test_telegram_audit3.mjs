// Audit3 Telegram regression tests (T3-43): behaviour tests for the
// finding areas that previously had no coverage.
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFile } from "node:fs/promises";
import test from "node:test";
import { pickEnv, VIEWER_BOT_ENV_KEYS, ADMIN_BOT_ENV_KEYS }
  from "../supabase/functions/_shared/env_allowlist.mjs";
import { telegramApiFetch } from "../supabase/functions/_shared/telegram_api.mjs";
import { safeText } from "../supabase/functions/_shared/telegram_text.mjs";
import { allowRate, _resetRateLimits }
  from "../supabase/functions/_shared/rate_limit.mjs";
import { secretAttemptAllowed, noteSecretFailure }
  from "../supabase/functions/_shared/secret_compare.mjs";
import { BOT_COMMANDS } from "../supabase/functions/_shared/telegram_bot_commands.mjs";
import { sendTelegramReleaseApk }
  from "../supabase/functions/_shared/telegram_apk_delivery.mjs";
import { createViewerFeatures }
  from "../supabase/functions/_shared/viewer_bot_features.mjs";
import { functionsHost } from "./register_nca_telegram_webhooks.mjs";

test("T3-1 manifest signing keys survive pickEnv for both bots", () => {
  const env = { NCA_RELEASE_MANIFEST_PUBLIC_KEY: "pub",
    NCA_EXPECTED_SIGNING_CERT_SHA256: "abc", TG_ADMIN_BOT_TOKEN: "x" };
  assert.equal(pickEnv(env, VIEWER_BOT_ENV_KEYS)
    .NCA_RELEASE_MANIFEST_PUBLIC_KEY, "pub");
  assert.equal(pickEnv(env, ADMIN_BOT_ENV_KEYS)
    .NCA_EXPECTED_SIGNING_CERT_SHA256, "abc");
  assert.equal(pickEnv(env, VIEWER_BOT_ENV_KEYS).TG_ADMIN_BOT_TOKEN, undefined);
});

test("T3-39 telegramApiFetch cannot be redirected or use odd methods", async () => {
  let seen;
  await telegramApiFetch(async (url, init) => { seen = init;
    return Response.json({ ok: true }); }, "tok", "getMe",
    { method: "POST", redirect: "follow" });
  assert.equal(seen.redirect, "error");
  assert.throws(() => telegramApiFetch(fetch, "tok", "getMe",
    { method: "DELETE" }), /not allowed/);
});

test("T3-38 safeText redacts scheme-less hosts, spaced keys, base64", () => {
  assert.doesNotMatch(safeText("see cdn.example.com/live/k.m3u8?t=1 now"),
    /cdn\.example/);
  assert.doesNotMatch(safeText("key_data = abcdef0123456789"), /abcdef/);
  assert.doesNotMatch(safeText("k AbC123xYz9QwErTyUiOpAsDfGhJk"), /AbC123/);
  assert.equal(safeText("beIN SPORTS 2"), "beIN SPORTS 2");
  const myanmar = safeText("မြန်မာ".repeat(30), 5);
  assert.ok([...myanmar].length <= 10);
});

test("T3-16 global bucket survives identity flood; no 2x boundary burst", () => {
  _resetRateLimits();
  assert.equal(allowRate("x-global", "all", 2, 60000, 1000), true);
  for (let i = 0; i < 5000; i++) allowRate("flood", "id" + i, 1, 60000, 1000);
  assert.equal(allowRate("x-global", "all", 2, 60000, 1000), true);
  assert.equal(allowRate("x-global", "all", 2, 60000, 1000), false);
  _resetRateLimits();
  assert.equal(allowRate("burst", "a", 2, 1000, 0), true);
  assert.equal(allowRate("burst", "a", 2, 1000, 0), true);
  // Just after the boundary the weighted previous window still counts.
  assert.equal(allowRate("burst", "a", 2, 1000, 1001), false);
});

test("T3-16 secret throttle ignores spoofable x-forwarded-for", () => {
  const req = (xff) => ({ headers: { get: (h) =>
    h === "x-forwarded-for" ? xff : null } });
  for (let i = 0; i < 30; i++) noteSecretFailure("t3-16", req("1.2.3." + i));
  assert.equal(secretAttemptAllowed("t3-16", req("9.9.9.9")), false);
});

test("T3-36 command menus have no duplicate aliases", () => {
  const viewer = BOT_COMMANDS.viewer.map(c => c.command);
  const admin = BOT_COMMANDS.admin.map(c => c.command);
  assert.ok(!viewer.includes("download"));
  assert.ok(!admin.includes("downloads"));
  assert.equal(admin[0], "start");
  assert.equal(new Set(viewer).size, viewer.length);
  assert.equal(new Set(admin).size, admin.length);
});

test("T3-19 register host needs SUPABASE_URL or explicit --prod", () => {
  assert.equal(functionsHost({}), null);
  assert.match(functionsHost({}, { prod: true }), /supabase\.co/);
  assert.match(functionsHost({ SUPABASE_URL: "https://abc.supabase.co" }),
    /abc\.supabase\.co/);
});

const apkBytes = new TextEncoder().encode("audit3-apk-fixture");
const apkSha = createHash("sha256").update(apkBytes).digest("hex");
function apkFetcher({ cachedSend }) {
  const calls = [];
  const fetcher = async (url, init = {}) => {
    const href = String(url);
    calls.push({ href, method: init.method || "GET", body: init.body });
    if (href.endsWith("/latest.json")) return Response.json({
      version_name: "9.9.0", build_number: 40000, abi: "arm64-v8a",
      apk_url: "https://raw.githubusercontent.com/nyeinchanaung75299-eng/football-stream-app/feed/public/releases/NCA-arm64-v8a-latest.apk",
      sha256: apkSha, size_bytes: apkBytes.byteLength,
    });
    if (href.endsWith(".apk")) return new Response(apkBytes);
    if (href.includes("rpc/claim_bot_delivery")) return Response.json(true);
    if (href.includes("rpc/release_bot_delivery")) return Response.json(true);
    if (href.includes("nca_bot_file_cache")) {
      if ((init.method || "GET") === "GET")
        return Response.json([{ file_id: "stale-id" }]);
      return new Response(null, { status: 204 });
    }
    if (new URL(href).hostname === "api.telegram.org") {
      const isForm = init.body instanceof FormData;
      if (!isForm) return cachedSend();
      return Response.json({ ok: true,
        result: { document: { file_id: "fresh-id" } } });
    }
    throw new Error("unexpected " + href);
  };
  return { fetcher, calls };
}
const apkEnv = { SUPABASE_URL: "https://db.example",
  SUPABASE_SERVICE_ROLE_KEY: "svc" };

test("T3-2 stale file_id evicts cache and falls back to fresh upload", async () => {
  const { fetcher, calls } = apkFetcher({
    cachedSend: () => Response.json(
      { ok: false, error_code: 400, description: "wrong file_id" },
      { status: 400 }),
  });
  const result = await sendTelegramReleaseApk({ kind: "viewer",
    chatId: 9001, token: "123456:fixture", fetcher, env: apkEnv });
  assert.equal(result.reused, false);
  assert.ok(calls.some(c => c.method === "DELETE" &&
    c.href.includes("nca_bot_file_cache")));
  assert.ok(calls.some(c => c.body instanceof FormData));
});

test("T3-2 blocked chat (403) keeps cache and does not re-upload", async () => {
  const { fetcher, calls } = apkFetcher({
    cachedSend: () => Response.json(
      { ok: false, error_code: 403, description: "bot was blocked" },
      { status: 403 }),
  });
  await assert.rejects(sendTelegramReleaseApk({ kind: "viewer",
    chatId: 9002, token: "123456:fixture", fetcher, env: apkEnv }),
    /chat_blocked/);
  assert.ok(!calls.some(c => c.method === "DELETE"));
  // T3-3: durable cooldown released on failure.
  assert.ok(calls.some(c => c.href.includes("release_bot_delivery")));
});

test("T3-21/T3-22/T3-23 viewer features: @bot, reminder names, duplicate", async () => {
  const matchId = "11111111-1111-4111-8111-111111111111";
  const lineId = "22222222-2222-4222-8222-222222222222";
  const fetcher = async (url, init = {}) => {
    const href = String(url);
    if (href.includes("nca_viewer_reminders?select=match_id"))
      return Response.json([{ match_id: matchId,
        due_at: "2026-11-06T12:50:00Z" }]);
    if (href.includes("/matches?"))
      return Response.json([{ id: matchId, home_team: "Team A",
        away_team: "Team B", kickoff_at: "2026-11-06T13:00:00Z" }]);
    if (href.includes("channel_lines?"))
      return Response.json([{ id: lineId, channel_id: matchId, label: "HD" }]);
    if (href.includes("/channels?"))
      return Response.json([{ id: matchId, name: "Fixture TV" }]);
    if (href.includes("rpc/add_viewer_report"))
      return Response.json("duplicate");
    if ((init.method || "GET") === "DELETE") return Response.json([]);
    return Response.json([]);
  };
  const features = createViewerFeatures({
    env: { SUPABASE_URL: "https://db.example",
      SUPABASE_SERVICE_ROLE_KEY: "svc", TG_VIEWER_BOT_TOKEN: "t" },
    fetcher, site: "https://viewer.example/",
    clock: () => new Date("2026-11-06T12:00:00Z"),
  });
  const list = await features.handle("/reminders@NCAFootballViewer_bot", 42);
  assert.match(list.keyboard.inline_keyboard[0][0].text, /Team A vs Team B/);
  const cancel = await features.handle("cancel:" + matchId, 42);
  assert.match(cancel.text, /already gone/);
  const dup = await features.handle("brokenok:" + lineId, 42);
  assert.match(dup.text, /Already reported today/);
});

test("T3-40/T3-41 audit3 migration carries retention + idempotent cron", async () => {
  const sql = await readFile(new URL(
    "../supabase/migrations/20261221120000_audit3_telegram.sql",
    import.meta.url), "utf8");
  for (const needle of ["release_bot_delivery", "nca_bot_search_tokens",
    "nca_bot_pending_actions", "'already'", "'not_mapped'",
    "nca_bot_file_cache where updated_at", "nca_bot_blocklist where",
    "cron.unschedule('nca-viewer-tools-retention')",
    "not exists (select 1 from cron.job"]) {
    assert.ok(sql.includes(needle), needle);
  }
});
