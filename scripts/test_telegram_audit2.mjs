// Audit2 Telegram regression tests (T38): one named test per finding area
// that previously had no coverage.
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import test from "node:test";
import { createTelegramHandler as createViewer } from "../supabase/functions/_shared/nca_telegram_bot.mjs";
import { createTelegramHandler as createAdmin } from "../supabase/functions/_shared/nca_private_admin_bot.mjs";
import { withTelegramUpdateDedup, telegramUpdateNeedsDedup }
  from "../supabase/functions/_shared/telegram_update_dedup.mjs";
import { createViewerFeatures } from "../supabase/functions/_shared/viewer_bot_features.mjs";
import { sendProjectBackup, BackupDeliveryError }
  from "../supabase/functions/_shared/telegram_project_backup.mjs";
import { sendTelegramReleaseApk, ReleaseDeliveryError }
  from "../supabase/functions/_shared/telegram_apk_delivery.mjs";
import { BOT_COMMANDS } from "../supabase/functions/_shared/telegram_bot_commands.mjs";
import { safeText } from "../supabase/functions/_shared/telegram_text.mjs";
import { _resetRateLimits } from "../supabase/functions/_shared/rate_limit.mjs";
import { registerWebhooks, validWebhookSecret } from "./register_nca_telegram_webhooks.mjs";
import { createHash } from "node:crypto";

const env = {
  TG_VIEWER_BOT_TOKEN: "viewer-token", TG_VIEWER_WEBHOOK_SECRET: "viewer-secret",
  TG_ADMIN_BOT_TOKEN: "admin-token", TG_ADMIN_WEBHOOK_SECRET: "admin-secret",
  TG_ADMIN_USER_IDS: "111", SUPABASE_URL: "https://db.example",
  SUPABASE_SERVICE_ROLE_KEY: "service-fixture",
};
const req = (text, { secret = "viewer-secret", chat = 42, type = "private",
  callback = false, update_id, lang } = {}) => new Request("https://edge.example", {
  method: "POST",
  headers: { "Content-Type": "application/json",
    "X-Telegram-Bot-Api-Secret-Token": secret },
  body: JSON.stringify({ ...(update_id ? { update_id } : {}),
    ...(callback
      ? { callback_query: { id: "cb1", data: text,
          from: { id: chat, language_code: lang },
          message: { message_id: 5, chat: { id: chat, type } } } }
      : { message: { text, from: { id: chat, language_code: lang },
          chat: { id: chat, type } } }) }),
});

test("T3/T22 dedup: completion-PATCH failure still 200; read-only skips claim; expensive fails open", async () => {
  let claims = 0, handled = 0;
  const fetcher = async (url, init) => {
    if (String(url).includes("claim_nca_bot_update")) {
      claims++; return Response.json("claimed");
    }
    return Response.json({}, { status: 500 }); // completion PATCH fails
  };
  const bot = withTelegramUpdateDedup(
    async () => { handled++; return Response.json({ ok: true }); },
    { mode: "viewer", env, fetcher });
  assert.equal((await bot(req("/unsubscribe", { update_id: 1 }))).status, 200);
  assert.equal(handled, 1);
  assert.equal((await bot(req("/start", { update_id: 2 }))).status, 200);
  assert.equal(claims, 1, "read-only command must not claim");
  assert.equal(telegramUpdateNeedsDedup("admin", "/build"), "expensive");
  assert.equal(telegramUpdateNeedsDedup("admin", "/health"), "expensive"); // T3-14
  assert.equal(telegramUpdateNeedsDedup("viewer", "/apk"), "mutation");
  const down = withTelegramUpdateDedup(
    async () => Response.json({ ok: true }),
    { mode: "admin", env, fetcher: async () => { throw new Error("down"); } });
  assert.equal((await down(req("/build",
    { secret: "admin-secret", chat: 111, update_id: 3 }))).status, 200);
  assert.equal((await down(req("/subscribe",
    { secret: "admin-secret", chat: 111, update_id: 4 }))).status, 503);
});

test("T2/T3/T15/T26/T37 migration carries schema, 10-min lease, caps, retention, Yangon day", async () => {
  const sql = await readFile(new URL(
    "../supabase/migrations/20261221090000_audit2_telegram.sql", import.meta.url), "utf8");
  for (const needle of [
    "create table if not exists public.nca_bot_preferences",
    "create table if not exists public.nca_bot_audit",
    "create table if not exists public.nca_bot_alert_state",
    "create table if not exists public.nca_bot_scheduler",
    "create table if not exists public.nca_bot_match_channels",
    "interval '10 minutes'", "global_cap", "nca_bot_blocklist",
    "interval '48 hours'", "interval '30 days'", "interval '90 days'",
    "Asia/Yangon", "claim_bot_delivery", "acquire_bot_lease",
    "toggle_channel_bot", "set_bot_prefs", "blocked_at",
  ]) assert.ok(sql.includes(needle), needle);
});

test("T5/T16 admin pulse stamps inactive-channel lines and respects lease", async () => {
  _resetRateLimits();
  const key = "a".repeat(64);
  const patches = [];
  const fetcher = async (url, init = {}) => {
    const href = String(url);
    if (href.includes("nca_bot_scheduler"))
      return Response.json([{ secret_sha256:
        createHash("sha256").update(key).digest("hex") }]);
    if (href.includes("rpc/acquire_bot_lease")) return Response.json(true);
    if (href.includes("nca_bot_preferences")) return Response.json([]);
    if (href.includes("channel_lines?") && (init.method || "GET") === "GET")
      return Response.json([{ id: "line-1", channel_id: "chan-1",
        stream_url: "https://stream.example/x.m3u8" }]);
    if (href.includes("channels?")) return Response.json(
      [{ id: "chan-1", name: "Off", is_active: false }]);
    if (init.method === "PATCH") {
      patches.push(JSON.parse(init.body));
      return new Response(null, { status: 204 });
    }
    return Response.json([]);
  };
  const handler = createAdmin({ mode: "admin", env, fetcher });
  const res = await handler(new Request("https://edge.example", {
    method: "POST", headers: { "x-nca-pulse-key": key }, body: "{}" }));
  assert.equal(res.status, 200);
  assert.equal(patches[0].telegram_probe_status, "unknown");
  assert.ok(patches[0].telegram_probe_checked_at);
});

test("T6 admin fixtures query windows kickoff before LIMIT", async () => {
  _resetRateLimits();
  let matchesUrl = "";
  const fetcher = async (url) => {
    const href = String(url);
    if (href.includes("api.telegram.org")) return Response.json({ ok: true, result: {} });
    if (href.includes("/matches?")) { matchesUrl = href; return Response.json([]); }
    return Response.json([]);
  };
  const handler = createAdmin({ mode: "admin", env, fetcher });
  await handler(req("/matches", { secret: "admin-secret", chat: 111 }));
  assert.match(matchesUrl, /kickoff_at=gte\./);
  assert.match(matchesUrl, /kickoff_at=lt\./);
});

test("T4 viewer /build is rate-limited per chat; T25 @OtherBot ignored; callback ack failure tolerated", async () => {
  _resetRateLimits();
  const sent = [];
  const fetcher = async (url, init = {}) => {
    const href = String(url);
    if (href.includes("api.github.com"))
      return Response.json({ workflow_runs: [] });
    if (href.includes("answerCallbackQuery"))
      return Response.json({ ok: false }, { status: 400 });
    if (href.includes("api.telegram.org")) {
      sent.push(JSON.parse(init.body));
      return Response.json({ ok: true, result: {} });
    }
    return Response.json([]);
  };
  const handler = createViewer({ mode: "viewer", env, fetcher });
  for (let i = 0; i < 3; i++)
    assert.equal((await handler(req("/build"))).status, 200);
  const before = sent.length;
  await handler(req("/build"));
  assert.equal(sent.length, before + 1, "one slow-down notice only");
  assert.match(sent.at(-1).text, /Slow down/);
  await handler(req("/build"));
  assert.equal(sent.length, before + 1, "then silent drop");
  _resetRateLimits();
  const sentBefore = sent.length;
  await handler(req("/today@SomeOtherBot"));
  assert.equal(sent.length, sentBefore);
  await handler(req("/channels", { callback: true }));
  assert.ok(sent.length > sentBefore, "command ran despite ack failure");
});

test("T7 APK cooldown is claimed before download (parallel same-chat rejected)", async () => {
  const apk = new TextEncoder().encode("apk-fixture");
  const sha = createHash("sha256").update(apk).digest("hex");
  let releaseManifest;
  const fetcher = async (url) => {
    const href = String(url);
    if (href.endsWith("latest.json")) {
      await new Promise(r => { releaseManifest = r; });
      return Response.json({ version_name: "9.8.0", build_number: 1,
        abi: "arm64-v8a", sha256: sha, size_bytes: apk.byteLength,
        apk_url: "https://raw.githubusercontent.com/nyeinchanaung75299-eng/football-stream-app/feed/public/releases/NCA-arm64-v8a-latest.apk" });
    }
    if (href.endsWith(".apk")) return new Response(apk);
    return Response.json({ ok: true, result: { document: { file_id: "f1" } } });
  };
  const first = sendTelegramReleaseApk(
    { kind: "viewer", chatId: 987654, token: "t", fetcher });
  await new Promise(r => setTimeout(r, 10));
  await assert.rejects(
    sendTelegramReleaseApk({ kind: "viewer", chatId: 987654, token: "t", fetcher }),
    e => e instanceof ReleaseDeliveryError && e.code === "cooldown");
  releaseManifest();
  await first;
});

test("T8 backup cooldown rejects repeat without fetching", async () => {
  const bytes = new Uint8Array([80, 75, 3, 4]);
  const sha = createHash("sha256").update(bytes).digest("hex");
  const manifest = { filename: "NCA-project-source.zip",
    scope: "source-and-recovery-instructions", size_bytes: bytes.length,
    source_commit: "a".repeat(40), sha256: sha };
  let calls = 0;
  const fetcher = async (url) => {
    calls++;
    if (String(url).endsWith(".json")) return Response.json(manifest);
    if (String(url).endsWith(".zip")) return new Response(bytes);
    return Response.json({ ok: true, result: { document: { file_id: "b1" } } });
  };
  await sendProjectBackup({ chatId: 555001, token: "t", fetcher });
  const after = calls;
  await assert.rejects(sendProjectBackup({ chatId: 555001, token: "t", fetcher }),
    e => e instanceof BackupDeliveryError && e.code === "cooldown");
  assert.equal(calls, after);
});

test("T13 register script rejects weak secrets and swapped tokens", async () => {
  assert.equal(validWebhookSecret("short"), false);
  assert.equal(validWebhookSecret("a".repeat(32)), true);
  const methods = [];
  const failures = await registerWebhooks({
    env: { TG_VIEWER_BOT_TOKEN: "vt", TG_ADMIN_BOT_TOKEN: "at",
      TG_VIEWER_WEBHOOK_SECRET: "v".repeat(32),
      TG_ADMIN_WEBHOOK_SECRET: "a".repeat(32) },
    fetcher: async (url) => {
      methods.push(String(url).split("/").at(-1));
      return Response.json({ ok: true, result: { username: "Wrong_bot" } });
    },
    log: { log() {}, error() {} },
  });
  assert.equal(failures, 2);
  assert.ok(!methods.includes("setWebhook"));
});

test("T19 expired toggle confirmation cannot flip a channel", async () => {
  _resetRateLimits();
  const sent = [];
  const channelId = "11111111-1111-4111-8111-111111111111";
  const fetcher = async (url, init = {}) => {
    const href = String(url);
    if (href.includes("api.telegram.org")) {
      sent.push(JSON.parse(init.body));
      return Response.json({ ok: true, result: {} });
    }
    if (href.includes("channels?"))
      return Response.json([{ id: channelId, name: "Chan", is_active: true }]);
    return Response.json([]);
  };
  const handler = createAdmin({ mode: "admin", env, fetcher });
  await handler(req("manageoff:" + channelId, // no expiry = old button
    { secret: "admin-secret", chat: 111, callback: true }));
  assert.match(sent.at(-1).text, /expired/);
});

test("T26/T30 forgetme deletes reminders+reports; Myanmar help", async () => {
  const calls = [];
  const features = createViewerFeatures({ env, site: "https://viewer.example/",
    fetcher: async (url, init = {}) => {
      calls.push({ url: String(url), method: init.method || "GET" });
      return Response.json([]);
    } });
  const reply = await features.handle("/forgetme", 42, "my");
  assert.match(reply.text, /ဖျက်ပြီးပါပြီ/);
  assert.deepEqual(calls.map(c => c.method),
    ["DELETE","DELETE","DELETE","DELETE","DELETE","DELETE"]); // favorites, reminders, reports, cooldown, sweep (T-11/T2-8)
  assert.match(calls[0].url, /nca_viewer_favorites/); // favorites first
  _resetRateLimits();
  const sent = [];
  const handler = createViewer({ mode: "viewer", env,
    fetcher: async (url, init = {}) => {
      if (String(url).includes("api.telegram.org")) {
        sent.push(JSON.parse(init.body));
        return Response.json({ ok: true, result: {} });
      }
      return Response.json([]);
    } });
  await handler(req("/help", { lang: "my" }));
  assert.match(sent.at(-1).text, /ရွေးပါ/);
  assert.match(sent.at(-1).text, /\/forgetme/);
});

test("T29 every registry command is implemented; T33 redaction; T36 single Telegram URL site", async () => {
  const viewerSrc = await readFile(new URL(
    "../supabase/functions/_shared/nca_telegram_bot.mjs", import.meta.url), "utf8");
  const featuresSrc = await readFile(new URL(
    "../supabase/functions/_shared/viewer_bot_features.mjs", import.meta.url), "utf8");
  const adminSrc = await readFile(new URL(
    "../supabase/functions/_shared/nca_private_admin_bot.mjs", import.meta.url), "utf8");
  for (const c of BOT_COMMANDS.viewer)
    // /start,/menu,/help are the viewer's fallback menu branch.
    assert.ok(["start", "menu", "help"].includes(c.command) ||
      (viewerSrc + featuresSrc).includes('"/' + c.command + '"') ||
      (viewerSrc + featuresSrc).includes("'" + "/" + c.command + "'"), c.command);
  for (const c of BOT_COMMANDS.admin)
    assert.ok(adminSrc.includes('"/' + c.command + '"') ||
      adminSrc.includes("'" + "/" + c.command + "'"), c.command);
  assert.equal(safeText("see https://x.example/key?k=1 now"), "see [link removed] now");
  assert.doesNotMatch(safeText("key_data=abcdef0123456789"), /abcdef/);
  assert.doesNotMatch(safeText("123456789:AAEabcdefghijklmnopqrstuvwxyz0123"), /AAE/);
  for (const src of [viewerSrc, featuresSrc, adminSrc])
    assert.ok(!src.includes("api.telegram.org/bot"), "wrapper only");
  assert.ok(!adminSrc.includes("force:start===0"), "T23 no force refresh");
});

test("T31 previous webhook secret accepted during rotation", async () => {
  _resetRateLimits();
  const sent = [];
  const handler = createViewer({ mode: "viewer",
    env: { ...env, TG_VIEWER_WEBHOOK_SECRET_PREV: "old-secret" },
    fetcher: async (url, init = {}) => {
      if (String(url).includes("api.telegram.org")) {
        sent.push(JSON.parse(init.body));
        return Response.json({ ok: true, result: {} });
      }
      return Response.json([]);
    } });
  assert.equal((await handler(req("/menu", { secret: "old-secret" }))).status, 200);
  assert.equal(sent.length, 1);
  assert.equal((await handler(req("/menu", { secret: "wrong" }))).status, 401);
});
