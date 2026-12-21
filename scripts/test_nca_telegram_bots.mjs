import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import test from "node:test";
import { createTelegramHandler as createViewerHandler } from "../supabase/functions/_shared/nca_telegram_bot.mjs";
import { createTelegramHandler as createAdminHandler } from "../supabase/functions/_shared/nca_private_admin_bot.mjs";
import { _resetRateLimits } from "../supabase/functions/_shared/rate_limit.mjs";

const env = {
  TG_VIEWER_BOT_TOKEN: "viewer-fixture-token",
  TG_VIEWER_WEBHOOK_SECRET: "viewer-fixture-secret",
  TG_ADMIN_BOT_TOKEN: "admin-fixture-token",
  TG_ADMIN_WEBHOOK_SECRET: "admin-fixture-secret",
  TG_ADMIN_USER_IDS: "4242",
  SUPABASE_URL: "https://supabase.example",
  SUPABASE_SERVICE_ROLE_KEY: "server-secret-never-send",
};
const viewerApk = new TextEncoder().encode("viewer-bot-apk-test-fixture");
const viewerSha = createHash("sha256").update(viewerApk).digest("hex");
const viewerMatch = {
  league: "Football League", home_team: "Team A", away_team: "Team B",
  kickoff_at: "2026-11-01T13:00:00Z", is_live: false,
  stream_url: "https://private.invalid/private.mpd",
  key_data: "very-sensitive-drm-key",
};
const channel = {
  id: "11111111-1111-4111-8111-111111111111", name: "beIN SPORTS 2 Australia",
  category: "beIN Sports", epg_id: "beINSports2.au", epg_source: "AU1",
  key_id: "secret-key-id", key_data: "drm-secret",
};
const mkRequest = (mode, text, user = 4242, secret = true, callback = false) => {
  const from = { id: user }, chat = { id: user, type: "private" };
  const update = callback ?
    { callback_query: { id: "callback-fixture", data: text, from, message: { chat } } } :
    { message: { text, from, chat } };
  return new Request("https://edge.example", {
    method: "POST", headers: {
      "Content-Type": "application/json",
      "X-Telegram-Bot-Api-Secret-Token": secret ?
        (mode === "viewer" ? env.TG_VIEWER_WEBHOOK_SECRET : env.TG_ADMIN_WEBHOOK_SECRET) : "wrong",
    }, body: JSON.stringify(update),
  });
};
function fixture(mode) {
  _resetRateLimits();
  const sent = [], dbPaths = [];
  const fetcher = async (input, options = {}) => {
    const url = new URL(input);
    if (url.host === "api.telegram.org") {
      const body = options.body instanceof FormData ? options.body : JSON.parse(options.body);
      sent.push({ method: url.pathname.split("/").at(-1), body });
      return Response.json({ ok: true, result: { message_id: 1 } });
    }
    if (url.host === "raw.githubusercontent.com") {
      if (url.pathname.endsWith("/latest.json")) return Response.json({
        version_name: "9.8.0", build_number: 30739, abi: "arm64-v8a",
        apk_url: "https://raw.githubusercontent.com/nyeinchanaung75299-eng/football-stream-app/feed/public/releases/NCA-arm64-v8a-latest.apk",
        sha256: viewerSha, size_bytes: viewerApk.byteLength,
      });
      if (url.pathname.endsWith("/NCA-arm64-v8a-latest.apk")) return new Response(viewerApk);
      throw Error("Unexpected release path");
    }
    if (url.host === "api.github.com") {
      return Response.json({ workflow_runs: [{
        name: "Build and Deploy Web Viewer", status: "completed", conclusion: "success",
        html_url: "https://github.com/example/actions/runs/1",
      }] });
    }
    assert.equal(url.host, "supabase.example");
    assert.equal(options.headers.apikey, env.SUPABASE_SERVICE_ROLE_KEY);
    assert.equal(options.headers.Authorization, "Bearer " + env.SUPABASE_SERVICE_ROLE_KEY);
    dbPaths.push(url.pathname + url.search);
    if (url.pathname.endsWith("/matches")) return Response.json([viewerMatch]);
    if (url.pathname.endsWith("/channel_lines")) return Response.json(
      url.searchParams.has("channel_id") ?
        [{ stream_type: "dash", health_status: "healthy", key_data: "drm-secret" }] :
        [{ health_status: "healthy" }, { health_status: "failed" }],
    );
    if (url.pathname.endsWith("/channels")) {
      if (options.headers.Prefer === "count=exact")
        return new Response("[]", { headers: { "content-range": "0-0/1" } });
      return Response.json(url.searchParams.has("id") ? [channel] : [channel]);
    }
    if (url.pathname.endsWith("/channel_lines") &&
        options.headers.Prefer === "count=exact")
      return new Response("[]", { headers: { "content-range": "0-0/1" } });
    throw new Error("Unexpected endpoint " + url.href);
  };
  // T21: admin tests exercise the production private-admin handler.
  const create = mode === "admin" ? createAdminHandler : createViewerHandler;
  return { handler: create({
    mode, env, fetcher, clock: () => new Date("2026-11-01T12:00:00Z"),
  }), sent, dbPaths };
}

test("invalid Telegram webhook secret is rejected before any database or outbound calls", async () => {
  const f = fixture("viewer");
  const response = await f.handler(mkRequest("viewer", "/today", 4242, false));
  assert.equal(response.status, 401);
  assert.equal(f.sent.length, 0);
  assert.equal(f.dbPaths.length, 0);
});

test("Viewer /today only displays published fixture metadata, never private streams or keys", async () => {
  const f = fixture("viewer");
  const response = await f.handler(mkRequest("viewer", "/today"));
  assert.equal(response.status, 200);
  assert.match(f.sent[0].body.text, /Team A vs Team B/);
  assert.match(f.sent[0].body.text, /01 Nov/);
  assert.doesNotMatch(f.sent[0].body.text, /key_data|drm-secret|private\.mpd|server-secret/i);
  assert.equal(f.dbPaths.length, 1);
  assert.match(f.dbPaths[0], /publish_state=eq\.published/);
});

test("Viewer /start offers explicit opt-in reminders and cancellation", async () => {
  const f = fixture("viewer");
  const response = await f.handler(mkRequest("viewer", "/start"));
  assert.equal(response.status, 200);
  assert.ok(f.sent[0].body.reply_markup.inline_keyboard.flat().some(b=>b.url?.includes('github.io')));
  assert.match(f.sent[0].body.text, /optional kickoff reminder/);
  assert.match(f.sent[0].body.text, /unsubscribe/);
});

test("Private Admin bot never makes a database call for an unapproved Telegram ID", async () => {
  const f = fixture("admin");
  const response = await f.handler(mkRequest("admin", "/health", 7777));
  assert.equal(response.status, 200);
  assert.equal(f.sent.length, 0);
  assert.equal(f.dbPaths.length, 0);
});

test("Admin health counts active channels and line statuses without private details", async () => {
  const f = fixture("admin");
  const response = await f.handler(mkRequest("admin", "/health"));
  assert.equal(response.status, 200);
  const healthText = f.sent.find(x => x.method === "sendMessage").body.text;
  assert.match(healthText, /Active channels: 1/);
  assert.match(healthText, /Healthy lines: 1/);
  assert.match(healthText, /Media probe FAILED: 1/);
  assert.doesNotMatch(healthText, /server-secret|key_data/i);
});

test("Admin beIN buttons fetch channel metadata, without sending DRM data or raw stream URL", async () => {
  const f = fixture("admin");
  const first = await f.handler(mkRequest("admin", "/bein"));
  assert.equal(first.status, 200);
  assert.equal(f.sent[0].body.reply_markup.inline_keyboard[0][0].text, "beIN SPORTS 2 Australia");
  const second = await f.handler(mkRequest("admin", "channel:" + channel.id, 4242, true, true));
  assert.equal(second.status, 200);
  assert.equal(f.sent[1].method, "answerCallbackQuery");
  assert.match(f.sent[2].body.text, /beIN SPORTS 2 Australia/);
  assert.match(f.sent[2].body.text, /Active lines: 1/);
  assert.doesNotMatch(f.sent[2].body.text, /key_data|drm-secret|private\.mpd|secret-key-id/i);
});

test("Admin /build presents current GitHub build summary", async () => {
  const f = fixture("admin");
  const response = await f.handler(mkRequest("admin", "/build"));
  assert.equal(response.status, 200);
  const buildText = f.sent.find(x => x.method === "sendMessage").body.text;
  assert.match(buildText, /Build and Deploy Web Viewer/);
  assert.match(buildText, /success/);
});

test("Admin /whoami securely returns only the requester's own ID before allowlisting", async () => {
  const f = fixture("admin");
  const response = await f.handler(mkRequest("admin", "/whoami", 7777));
  assert.equal(response.status, 200);
  assert.match(f.sent[0].body.text, /7777/);
  assert.equal(f.dbPaths.length, 0);
});

test("Private Admin bot cannot be used in a group even by an approved user", async () => {
  const f = fixture("admin");
  const update = { message: { text: "/health", from: { id: 4242 }, chat: { id: -111, type: "group" } } };
  const response = await f.handler(new Request("https://edge.example", {
    method: "POST", headers: {
      "X-Telegram-Bot-Api-Secret-Token": env.TG_ADMIN_WEBHOOK_SECRET,
      "Content-Type": "application/json",
    }, body: JSON.stringify(update),
  }));
  assert.equal(response.status, 200);
  assert.equal(f.sent.length, 0);
  assert.equal(f.dbPaths.length, 0);
});

test("Viewer /menu has useful buttons including APK, reminders, channels and build", async () => {
  const f = fixture("viewer");
  const response = await f.handler(mkRequest("viewer", "/menu"));
  assert.equal(response.status, 200);
  const labels = f.sent.at(-1).body.reply_markup.inline_keyboard.flat().map(b => b.text);
  assert.ok(labels.some(x => x.includes("Viewer APK")));
  assert.ok(labels.some(x => x.includes("My reminders")));
  assert.ok(labels.some(x => x.includes("Channels")));
  assert.ok(labels.some(x => x.includes("Build")));
});

test("Viewer /apk sends verified ARM64 file to the private chat, not just an APK link", async () => {
  const f = fixture("viewer");
  const response = await f.handler(mkRequest("viewer", "/apk"));
  assert.equal(response.status, 200);
  assert.equal(f.sent.filter(x => x.method === "sendDocument").length, 1);
  assert.equal(f.sent.filter(x => x.method === "sendMessage").length, 0);
  const form = f.sent.find(x => x.method === "sendDocument").body;
  assert.ok(form instanceof FormData);
  assert.equal(form.get("chat_id"), "4242");
  assert.equal(form.get("document").name, "NCA-Viewer-arm64.apk");
  assert.equal(form.get("document").size, viewerApk.byteLength);
});

test("Viewer /apk inline callback acknowledges button and sends verified document", async () => {
  const f = fixture("viewer");
  const response = await f.handler(mkRequest("viewer", "/apk", 4243, true, true));
  assert.equal(response.status, 200);
  assert.deepEqual(f.sent.map(x => x.method), ["answerCallbackQuery", "sendChatAction", "sendDocument"]);
});

// --- B2-39 operator script tests ---
import { mkdtemp as mkdtempOp, readFile as readFileOp, stat, writeFile as writeFileOp, chmod, readdir } from 'node:fs/promises';
import { tmpdir as tmpdirOp } from 'node:os';
import { join as joinOp } from 'node:path';
import { writePrivateJsonSync } from './private_file.mjs';
import { telegramCall, registerWebhooks } from './register_nca_telegram_webhooks.mjs';
test('B2-39 private JSON write replaces loose permissions atomically', async () => {
  const dir = await mkdtempOp(joinOp(tmpdirOp(), 'private-file-'));
  const path = joinOp(dir, 'audited-private.json');
  await writeFileOp(path, '{"old":true}');
  await chmod(path, 0o644);
  writePrivateJsonSync(path, { fresh: true });
  assert.equal((await stat(path)).mode & 0o777, 0o600);
  assert.deepEqual(JSON.parse(await readFileOp(path, 'utf8')), { fresh: true });
  assert.deepEqual(await readdir(dir), ['audited-private.json']);
});

test('B2-39 telegram calls are time-bounded and size-bounded', async () => {
  let seenSignal;
  const ok = await telegramCall('token-fixture', 'setWebhook', {}, {
    fetcher: async (url, options) => {
      seenSignal = options.signal;
      assert.equal(options.redirect, 'error');
      return Response.json({ ok: true, result: true });
    },
  });
  assert.equal(ok.result, true);
  assert.ok(seenSignal instanceof AbortSignal);
  await assert.rejects(
    () => telegramCall('token-fixture', 'setWebhook', {}, {
      fetcher: async () => new Response('x'.repeat(128 * 1024)),
    }),
    /exceeds size limit/);
  await assert.rejects(
    () => telegramCall('token-fixture', 'setWebhook', {}, {
      fetcher: async () => Response.json({ ok: false }, { status: 401 }),
    }),
    error => !error.message.includes('token-fixture'));
});

test('B2-39 webhook registration reports missing secrets without calling Telegram', async () => {
  let calls = 0;
  const failures = await registerWebhooks({
    env: {},
    fetcher: async () => { calls++; return Response.json({ ok: true, result: true }); },
    log: { log() {}, error() {} },
  });
  assert.equal(failures, 2);
  assert.equal(calls, 0);
});
