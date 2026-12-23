// Improvements Telegram batch tests: NEW-T1..T6, B3 #28/#29, F8 #97/#98.
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFile } from "node:fs/promises";
import test from "node:test";
import { createTelegramHandler as createViewer }
  from "../supabase/functions/_shared/nca_telegram_bot.mjs";
import { createTelegramHandler as createAdmin }
  from "../supabase/functions/_shared/nca_private_admin_bot.mjs";
import { createViewerFeatures, normalizeTeam }
  from "../supabase/functions/_shared/viewer_bot_features.mjs";
import { BOT_COMMANDS, BOT_COMMANDS_MY }
  from "../supabase/functions/_shared/telegram_bot_commands.mjs";
import { telegramUpdateNeedsDedup }
  from "../supabase/functions/_shared/telegram_update_dedup.mjs";
import { _resetRateLimits } from "../supabase/functions/_shared/rate_limit.mjs";

const matchId = "11111111-1111-4111-8111-111111111111";
const key = "a".repeat(64);
const pulseReq = (header) => new Request("https://edge.example", {
  method: "POST", headers: { [header]: key }, body: "{}",
});

// ---------- viewer features fixture (stateful reminders/favorites) ----------
function viewerFixture({ kickoff = "2026-11-06T12:10:00Z", sendDelayMs = 0 } = {}) {
  const reminders = new Map(); // chat:match -> row
  const favorites = [];
  const sent = [];
  const sendStats = { inFlight: 0, maxInFlight: 0 };
  const match = { id: matchId, home_team: "Arsenal", away_team: "Chelsea",
    league: "Premier League", kickoff_at: kickoff, is_live: false,
    is_finished: false, is_featured: true };
  const fetcher = async (url, init = {}) => {
    const href = String(url), method = init.method || "GET";
    const body = init.body ? JSON.parse(init.body) : null;
    if (new URL(href).hostname === "api.telegram.org") {
      sent.push(body);
      sendStats.inFlight++;
      sendStats.maxInFlight = Math.max(sendStats.maxInFlight, sendStats.inFlight);
      if (sendDelayMs) await new Promise(r => setTimeout(r, sendDelayMs));
      sendStats.inFlight--;
      return Response.json({ ok: true, result: {} });
    }
    if (href.includes("nca_viewer_scheduler"))
      return Response.json([{ secret_sha256:
        createHash("sha256").update(key).digest("hex") }]);
    if (href.includes("rpc/add_viewer_reminder")) {
      reminders.set(body.p_chat_id + ":" + body.p_match_id,
        { chat_id: body.p_chat_id, match_id: body.p_match_id,
          due_at: body.p_due_at, delivered_at: null, retry_after: null });
      return Response.json("ok");
    }
    if (href.includes("rpc/add_viewer_favorite")) {
      if (favorites.some(x => x.chat_id === body.p_chat_id &&
          (x.team_key === body.p_team_key || x.team_key === body.p_legacy_key)))
        return Response.json("exists");
      if (favorites.filter(x => x.chat_id === body.p_chat_id).length >= 10)
        return Response.json("cap");
      favorites.push({ chat_id: body.p_chat_id, team_key: body.p_team_key,
        team_name: body.p_team_name, language_code: body.p_language_code });
      return Response.json("ok");
    }
    if (href.includes("rpc/queue_favorite_reminders")) {
      let queued = 0;
      for (const row of body.p_rows) {
        const k = row.chat_id + ":" + row.match_id;
        if (!reminders.has(k)) {
          reminders.set(k, { ...row, delivered_at: null, retry_after: null });
          queued++;
        }
      }
      return Response.json(queued);
    }
    if (href.includes("/matches?")) return Response.json([match]);
    if (href.includes("nca_viewer_favorites")) {
      if (method === "POST") {
        if (favorites.some(f => f.chat_id === body.chat_id &&
            f.team_key === body.team_key)) return Response.json([]);
        favorites.push(body); return Response.json([body]);
      }
      if (method === "DELETE") {
        const chat = Number(new URL(href).searchParams.get("chat_id").slice(3));
        for (let i = favorites.length - 1; i >= 0; i--)
          if (favorites[i].chat_id === chat) favorites.splice(i, 1);
        return Response.json([]);
      }
      const u = new URL(href);
      if (u.searchParams.has("team_key"))
        return Response.json(favorites.filter(f =>
          href.includes(encodeURIComponent('"' + f.team_key + '"'))));
      const chat = Number(u.searchParams.get("chat_id").slice(3));
      return Response.json(favorites.filter(f => f.chat_id === chat));
    }
    if (href.includes("nca_viewer_reminders")) {
      const u = new URL(href);
      if (method === "POST") { // favorite bulk insert, ignore-duplicates
        const inserted = [];
        for (const row of body) {
          const k = row.chat_id + ":" + row.match_id;
          if (!reminders.has(k)) {
            reminders.set(k, { ...row, delivered_at: null, retry_after: null });
            inserted.push(row);
          }
        }
        return Response.json(inserted);
      }
      if (method === "PATCH") {
        const chat = u.searchParams.get("chat_id")?.slice(3);
        const mid = u.searchParams.get("match_id")?.slice(3);
        const rows = [...reminders.values()].filter(r =>
          String(r.chat_id) === chat && (!mid || r.match_id === mid) &&
          (!href.includes("delivered_at=is.null") || !r.delivered_at) &&
          (!href.includes("retry_after") || !r.retry_after ||
            r.retry_after < "2026-11-06T12:00:00.000Z"));
        for (const r of rows) Object.assign(r, body);
        return Response.json(rows);
      }
      if (method === "DELETE") {
        for (const [k, r] of reminders)
          if (String(r.chat_id) === u.searchParams.get("chat_id")?.slice(3))
            reminders.delete(k);
        return Response.json([]);
      }
      // due query
      return Response.json([...reminders.values()].filter(r =>
        !r.delivered_at && !r.blocked_at &&
        (!r.retry_after || r.retry_after < "2026-11-06T12:00:00.000Z"))
        .slice(0, 100));
    }
    return Response.json([]);
  };
  const features = createViewerFeatures({
    env: { SUPABASE_URL: "https://db.example",
      SUPABASE_SERVICE_ROLE_KEY: "svc", TG_VIEWER_BOT_TOKEN: "t" },
    fetcher, site: "https://viewer.example/",
    clock: () => new Date("2026-11-06T12:00:00Z"),
  });
  return { features, reminders, favorites, sent, sendStats };
}

test("NEW-T5/#28 reminder confirmation + pulse message are Myanmar", async () => {
  const f = viewerFixture();
  const reply = await f.features.handle("remind:" + matchId, 42, "my");
  assert.match(reply.text, /သတိပေးချက် ထားပြီးပါပြီ/);
  assert.equal(reply.keyboard.inline_keyboard[0][0].text, "ပွဲကြည့်ရန်");
  assert.equal(reply.keyboard.inline_keyboard[0][1].text,
    "သတိပေးချက် ပယ်ဖျက်ရန်");
  assert.equal([...f.reminders.values()][0].language_code, "my");
  const res = await f.features.pulse(pulseReq("x-nca-viewer-pulse-key"));
  assert.deepEqual(await res.json(), { ok: true, delivered: 1, failed: 0 });
  assert.match(f.sent[0].text, /ပွဲ စတော့မည်/);
  assert.equal(f.sent[0].reply_markup.inline_keyboard[0][0].text, "ပွဲကြည့်ရန်");
});

test("NEW-T2 pulse drains a 250-reminder backlog in one pulse", async () => {
  const f = viewerFixture();
  for (let i = 0; i < 250; i++)
    f.reminders.set((1000 + i) + ":" + matchId,
      { chat_id: 1000 + i, match_id: matchId,
        due_at: "2026-11-06T12:00:00Z", delivered_at: null,
        retry_after: null, language_code: "my" });
  const res = await f.features.pulse(pulseReq("x-nca-viewer-pulse-key"));
  assert.deepEqual(await res.json(), { ok: true, delivered: 250, failed: 0 });
  assert.equal(f.sent.length, 250);
});

test("#29 favorite add/list/remove + pulse alert; cancel tombstone holds", async () => {
  const f = viewerFixture();
  const added = await f.features.handle("/fav arsenal", 42, "my");
  assert.match(added.text, /Arsenal/);
  assert.equal(f.favorites[0].team_key, "arsenal");
  const list = await f.features.handle("/favs", 42, "my");
  assert.match(list.text, /ကြိုက်သောအသင်းများ \(1\/10\)/);
  // Pulse: favorite scan queues + delivers before kickoff.
  const res = await f.features.pulse(pulseReq("x-nca-viewer-pulse-key"));
  assert.deepEqual(await res.json(), { ok: true, delivered: 1, failed: 0 });
  assert.match(f.sent[0].text, /Arsenal vs Chelsea/);
  // Second pulse: delivered row suppresses a duplicate.
  const res2 = await f.features.pulse(pulseReq("x-nca-viewer-pulse-key"));
  assert.deepEqual(await res2.json(), { ok: true, delivered: 0, failed: 0 });
  // Cancel tombstone: a fresh chat cancels, scan must not recreate.
  const g = viewerFixture();
  await g.features.handle("/fav Arsenal", 7, "en");
  await g.features.handle("remind:" + matchId, 7, "en");
  const cancelled = await g.features.handle("cancel:" + matchId, 7, "en");
  assert.match(cancelled.text, /cancelled/);
  const res3 = await g.features.pulse(pulseReq("x-nca-viewer-pulse-key"));
  assert.deepEqual(await res3.json(), { ok: true, delivered: 0, failed: 0 });
  assert.equal(g.sent.length, 0);
  const removed = await f.features.handle("/unfav Arsenal", 42, "my");
  assert.match(removed.text, /ဖယ်ပြီးပါပြီ/);
  assert.equal(f.favorites.length, 0);
  assert.equal(normalizeTeam("  Man. United! "), "man united");
});

// ---------- viewer bot: search / inline / menu ----------
function viewerBotFixture() {
  _resetRateLimits();
  const sent = [];
  const match = { id: matchId, home_team: "Arsenal", away_team: "Chelsea",
    league: "Premier League", kickoff_at: "2026-11-06T13:00:00Z",
    is_live: true, is_finished: false, home_score: 1, away_score: 0 };
  const fetcher = async (url, init = {}) => {
    const href = String(url);
    if (new URL(href).hostname === "api.telegram.org") {
      sent.push({ method: href.split("/").at(-1),
        body: JSON.parse(init.body) });
      return Response.json({ ok: true, result: {} });
    }
    if (href.includes("rpc/add_viewer_favorite")) {
      if (favorites.some(x => x.chat_id === body.p_chat_id &&
          (x.team_key === body.p_team_key || x.team_key === body.p_legacy_key)))
        return Response.json("exists");
      if (favorites.filter(x => x.chat_id === body.p_chat_id).length >= 10)
        return Response.json("cap");
      favorites.push({ chat_id: body.p_chat_id, team_key: body.p_team_key,
        team_name: body.p_team_name, language_code: body.p_language_code });
      return Response.json("ok");
    }
    if (href.includes("rpc/queue_favorite_reminders")) {
      let queued = 0;
      for (const row of body.p_rows) {
        const k = row.chat_id + ":" + row.match_id;
        if (!reminders.has(k)) {
          reminders.set(k, { ...row, delivered_at: null, retry_after: null });
          queued++;
        }
      }
      return Response.json(queued);
    }
    if (href.includes("/matches?")) return Response.json([match]);
    return Response.json([]);
  };
  const handler = createViewer({ mode: "viewer",
    env: { TG_VIEWER_BOT_TOKEN: "t", TG_VIEWER_WEBHOOK_SECRET: "s",
      SUPABASE_URL: "https://db.example", SUPABASE_SERVICE_ROLE_KEY: "svc" },
    fetcher, clock: () => new Date("2026-11-06T12:00:00Z") });
  const req = (update) => new Request("https://edge.example", {
    method: "POST",
    headers: { "Content-Type": "application/json",
      "X-Telegram-Bot-Api-Secret-Token": "s" },
    body: JSON.stringify(update) });
  return { handler, sent, req };
}

test("#97 /search + inline search + Myanmar menu", async () => {
  const f = viewerBotFixture();
  const from = { id: 42, language_code: "my" };
  const chat = { id: 42, type: "private" };
  await f.handler(f.req({ message: { text: "/search arsenal", from, chat } }));
  const search = f.sent.find(x => x.method === "sendMessage");
  assert.match(search.body.text, /ရှာတွေ့သောပွဲများ/);
  assert.match(search.body.text, /Arsenal vs Chelsea/);
  await f.handler(f.req({ inline_query:
    { id: "iq1", from, query: "chelsea" } }));
  const inline = f.sent.find(x => x.method === "answerInlineQuery");
  assert.equal(inline.body.results.length, 1);
  assert.match(inline.body.results[0].title, /Arsenal vs Chelsea/);
  assert.match(inline.body.results[0].input_message_content.message_text,
    /NCA တွင် ကြည့်ရန်/);
  await f.handler(f.req({ message: { text: "/menu", from, chat } }));
  const menu = f.sent.filter(x => x.method === "sendMessage").at(-1);
  const labels = menu.body.reply_markup.inline_keyboard.flat()
    .map(b => b.text).join(" ");
  assert.match(labels, /ယနေ့ပွဲများ/);
  assert.match(labels, /ကြိုက်သောအသင်း/);
  // Myanmar native-menu descriptions mirror the English command set.
  assert.deepEqual(BOT_COMMANDS_MY.viewer.map(c => c.command),
    BOT_COMMANDS.viewer.map(c => c.command));
  assert.equal(telegramUpdateNeedsDedup("viewer", "/fav Arsenal"), "mutation");
  assert.equal(telegramUpdateNeedsDedup("viewer", "/search Arsenal"), "expensive");
  assert.equal(telegramUpdateNeedsDedup("admin", "/digest on"), "mutation");
});

// ---------- admin pulse fixture ----------
function adminFixture({ lines = [], matches = [], sendStatus = 200,
  totalLines = lines.length, storedScores = [], digestSubs = [],
  patchDelayMs = 0,
  clock = () => new Date("2026-11-06T12:00:00Z") } = {}) {
  _resetRateLimits();
  const sent = [], patches = [], claims = new Set(), claimDeletes = [];
  const scorePosts = [], digestWrites = [];
  const patchStats = { inFlight: 0, maxInFlight: 0 };
  const fetcher = async (url, init = {}) => {
    const href = String(url), method = init.method || "GET";
    const body = init.body ? JSON.parse(init.body) : null;
    if (new URL(href).hostname === "api.telegram.org") {
      sent.push({ method: href.split("/").at(-1), body });
      return sendStatus === 200
        ? Response.json({ ok: true, result: { message_id: 1 } })
        : Response.json({ ok: false, error_code: sendStatus },
            { status: sendStatus });
    }
    if (href.includes("nca_bot_scheduler"))
      return Response.json([{ secret_sha256:
        createHash("sha256").update(key).digest("hex") }]);
    if (href.includes("rpc/acquire_bot_lease")) return Response.json(true);
    if (init.headers?.Prefer === "count=exact") {
      const total = href.includes("channel_lines") ? totalLines : 3;
      return new Response("[]",
        { headers: { "content-range": "0-0/" + total } });
    }
    if (href.includes("nca_bot_alert_state")) {
      if (method === "POST") {
        const k = body.chat_id + ":" + body.event_key;
        if (claims.has(k)) return Response.json([]);
        claims.add(k); return Response.json([body]);
      }
      if (method === "DELETE") {
        claimDeletes.push(href);
        for (const k of [...claims])
          if (href.includes(encodeURIComponent(k.split(":").slice(1).join(":"))))
            claims.delete(k);
        return Response.json([]);
      }
      const wanted = new URL(href).searchParams.get("event_key")?.slice(3);
      return Response.json([...claims].map(k => ({
        chat_id: Number(k.split(":")[0]),
        event_key: k.split(":").slice(1).join(":") }))
        .filter(r => !wanted || r.event_key === wanted));
    }
    if (href.includes("nca_bot_delivery_attempts"))
      return Response.json([]);
    if (href.includes("nca_bot_score_state")) {
      if (method === "POST") { scorePosts.push(body); return Response.json(body); }
      if (method === "DELETE") return Response.json([]);
      return Response.json(storedScores);
    }
    if (href.includes("nca_bot_digest_subs")) {
      if (method === "POST" || method === "DELETE") {
        digestWrites.push({ method, body, href });
        return Response.json(body ? [body] : []);
      }
      return Response.json(digestSubs);
    }
    if (href.includes("nca_bot_preferences"))
      return Response.json([{ chat_id: 111, alert_enabled: true,
        monitor_enabled: true, football_enabled: true }]);
    if (href.includes("channel_lines")) {
      if (method === "PATCH") {
        patches.push(body);
        patchStats.inFlight++;
        patchStats.maxInFlight = Math.max(patchStats.maxInFlight, patchStats.inFlight);
        if (patchDelayMs) await new Promise(r => setTimeout(r, patchDelayMs));
        patchStats.inFlight--;
        return Response.json([body]);
      }
      return Response.json(lines);
    }
    if (href.includes("/channels"))
      return Response.json([{ id: "chan-1", name: "Fixture TV",
        category: "Sports", is_active: true }]);
    if (href.includes("/matches")) return Response.json(matches);
    return Response.json([]);
  };
  const handler = createAdmin({ mode: "admin",
    env: { TG_ADMIN_BOT_TOKEN: "t", TG_ADMIN_WEBHOOK_SECRET: "s",
      TG_ADMIN_USER_IDS: "111", SUPABASE_URL: "https://db.example",
      SUPABASE_SERVICE_ROLE_KEY: "svc" },
    fetcher, clock });
  return { handler, sent, patches, claims, claimDeletes, scorePosts,
    digestWrites, patchStats };
}
const failingLine = { id: "line-1", channel_id: "chan-1",
  stream_url: "https://127.0.0.1:9/x.m3u8", telegram_probe_status: "failed",
  telegram_probe_failure_streak: 1,
  telegram_probe_checked_at: "2026-11-06T11:00:00Z",
  playback_status: "unknown", is_active: true,
  health_status: "failed", label: "HD", stream_type: "hls",
  last_checked_at: "2026-11-06T11:00:00Z" };

test("NEW-T1 ambiguous alert failure keeps claim (no duplicate retry)", async () => {
  // Probe target is unreachable (connection refused => unknown, so use
  // a 500 via a local URL is not possible here); instead drive the
  // readiness/kickoff alert path with a failing Telegram send.
  const match = { id: matchId, home_team: "Arsenal", away_team: "Chelsea",
    league: "Premier League", kickoff_at: "2026-11-06T12:10:00Z",
    is_live: false, is_finished: false, is_featured: false,
    home_score: null, away_score: null };
  const f = adminFixture({ matches: [match], sendStatus: 500 });
  const res = await f.handler(pulseReq("x-nca-pulse-key"));
  assert.equal(res.status, 200);
  assert.equal(f.sent.length, 1, "one send attempt");
  assert.equal(f.claimDeletes.length, 0, "claim kept on ambiguous 500");
  assert.ok([...f.claims].some(k => k.includes(":kickoff")));
  // Next pulse: claim exists, so no duplicate send.
  await f.handler(pulseReq("x-nca-pulse-key"));
  assert.equal(f.sent.length, 1);
});

test("NEW-T1 Telegram 429 releases claim so the alert can retry", async () => {
  const match = { id: matchId, home_team: "Arsenal", away_team: "Chelsea",
    league: "Premier League", kickoff_at: "2026-11-06T12:10:00Z",
    is_live: false, is_finished: false, is_featured: false,
    home_score: null, away_score: null };
  const f = adminFixture({ matches: [match], sendStatus: 429 });
  await f.handler(pulseReq("x-nca-pulse-key"));
  assert.equal(f.claimDeletes.length, 1, "claim released on 429");
  assert.equal(f.sent.length, 2, "retry_after honoured inside pulse (T-5)");
  await f.handler(pulseReq("x-nca-pulse-key"));
  assert.equal(f.sent.length, 4, "next pulse retries again after 429");
});

test("NEW-T3 probe batch scales past 40 for a 1200-line catalog", async () => {
  const lines = Array.from({ length: 100 }, (_, i) => ({
    ...failingLine, id: "line-" + i, channel_id: "chan-gone",
    telegram_probe_failure_streak: 0 }));
  const f = adminFixture({ lines, totalLines: 1200 });
  const res = await f.handler(pulseReq("x-nca-pulse-key"));
  const summary = await res.json();
  assert.equal(summary.probe_rotation_target, 80);
  assert.equal(summary.probe_attempted, 100);
  assert.equal(summary.probe_backlog, 0); // T-18: backlog vs rotation target
  assert.equal(summary.probe_total_lines, 1200);
});

test("NEW-T4 durable score baseline alerts goal after cold start", async () => {
  const match = { id: matchId, home_team: "Arsenal", away_team: "Chelsea",
    league: "Premier League", kickoff_at: "2026-11-06T11:30:00Z",
    is_live: true, is_finished: false, is_featured: true,
    home_score: 1, away_score: 1 };
  const f = adminFixture({ matches: [match],
    storedScores: [{ match_id: matchId, total_goals: 1 }] });
  await f.handler(pulseReq("x-nca-pulse-key"));
  const goal = f.sent.find(x => /GOAL/.test(x.body?.text || ""));
  assert.ok(goal, "goal alert from durable baseline");
  assert.deepEqual(f.scorePosts.at(-1),
    [{ match_id: matchId, total_goals: 2, home_score: 1, away_score: 1,
       updated_at: "2026-11-06T12:00:00.000Z" }]);
  // Same score as stored: no goal alert.
  const g = adminFixture({ matches: [match],
    storedScores: [{ match_id: matchId, total_goals: 2 }] });
  await g.handler(pulseReq("x-nca-pulse-key"));
  assert.ok(!g.sent.some(x => /GOAL/.test(x.body?.text || "")));
});

test("#98 digest command + daily pulse digest (Myanmar, once/day)", async () => {
  // 01:35 UTC = 08:05 MMT, inside the digest window.
  const clock = () => new Date("2026-11-06T01:35:00Z");
  const match = { id: matchId, home_team: "Arsenal", away_team: "Chelsea",
    league: "Premier League", kickoff_at: "2026-11-06T13:00:00Z",
    is_live: false, is_finished: false, is_featured: true,
    home_score: null, away_score: null };
  const f = adminFixture({ matches: [match], lines: [failingLine],
    digestSubs: [{ chat_id: 111 }], clock });
  await f.handler(pulseReq("x-nca-pulse-key"));
  const digest = f.sent.find(x => /နေ့စဉ် အကျဉ်းချုပ်/.test(x.body?.text || ""));
  assert.ok(digest, "digest sent in window");
  assert.match(digest.body.text, /ယနေ့ပွဲ: 1 ပွဲ/);
  assert.match(digest.body.text, /Quota:/);
  const before = f.sent.length;
  await f.handler(pulseReq("x-nca-pulse-key"));
  assert.equal(f.sent.filter(x =>
    /နေ့စဉ် အကျဉ်းချုပ်/.test(x.body?.text || "")).length, 1,
    "digest deduped per day");
  assert.ok(f.sent.length >= before);
  // /digest on writes the subscription.
  _resetRateLimits();
  const res = await f.handler(new Request("https://edge.example", {
    method: "POST",
    headers: { "Content-Type": "application/json",
      "X-Telegram-Bot-Api-Secret-Token": "s" },
    body: JSON.stringify({ message: { text: "/digest on",
      from: { id: 111 }, chat: { id: 111, type: "private" } } }) }));
  assert.equal(res.status, 200);
  assert.ok(f.digestWrites.some(w => w.method === "POST"));
  assert.ok(f.sent.some(x => /Daily digest ဖွင့်ပြီးပါပြီ/.test(x.body?.text || "")));
});

test("improvements migration carries favorites/score/digest/language", async () => {
  const sql = await readFile(new URL(
    "../supabase/migrations/20261221140000_improvements_telegram.sql",
    import.meta.url), "utf8");
  for (const needle of ["language_code", "nca_viewer_favorites",
    "nca_bot_score_state", "nca_bot_digest_subs",
    "enable row level security", "to service_role"])
    assert.ok(sql.includes(needle), needle);
});

test("reminder pulse sends 16-wide so a popular-match backlog drains", async () => {
  const f = viewerFixture({ sendDelayMs: 15 });
  for (let i = 0; i < 64; i++)
    f.reminders.set((2000 + i) + ":" + matchId,
      { chat_id: 2000 + i, match_id: matchId,
        due_at: "2026-11-06T12:00:00Z", delivered_at: null,
        retry_after: null, language_code: "my" });
  const res = await f.features.pulse(pulseReq("x-nca-viewer-pulse-key"));
  assert.deepEqual(await res.json(), { ok: true, delivered: 64, failed: 0 });
  assert.ok(f.sendStats.maxInFlight > 8,
    "send concurrency must exceed the old 8 workers, saw " +
    f.sendStats.maxInFlight);
  assert.ok(f.sendStats.maxInFlight <= 16);
});

test("probe wave widens for a 2400-line catalog (30min rotation)", async () => {
  const lines = Array.from({ length: 48 }, (_, i) => ({
    ...failingLine, id: "line-" + i, channel_id: "chan-gone",
    telegram_probe_failure_streak: 0 }));
  const f = adminFixture({ lines, totalLines: 2400, patchDelayMs: 15 });
  const res = await f.handler(pulseReq("x-nca-pulse-key"));
  const summary = await res.json();
  assert.equal(summary.probe_rotation_target, 160);
  assert.equal(summary.probe_attempted, 48);
  assert.ok(f.patchStats.maxInFlight > 12,
    "probe wave must exceed the old 12, saw " + f.patchStats.maxInFlight);
  assert.ok(f.patchStats.maxInFlight <= 24);
});
