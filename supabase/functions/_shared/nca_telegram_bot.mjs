import { withTelegramUpdateDedup } from './telegram_update_dedup.mjs';
import { createViewerFeatures, viewerStrings } from './viewer_bot_features.mjs';
import { sendTelegramReleaseApk, ReleaseDeliveryError } from './telegram_apk_delivery.mjs';
import { readLimitedJson, readLimitedBytes } from './limited_body.mjs';
import { allowRate } from './rate_limit.mjs';
import { sameSecret, secretAttemptAllowed, noteSecretFailure } from './secret_compare.mjs';
import { telegramApiFetch } from './telegram_api.mjs';
import { safeText } from './telegram_text.mjs';
import { BOT_COMMANDS } from './telegram_bot_commands.mjs';
// NCA Viewer Telegram bot: private webhook commands backed by safe Supabase
// metadata. NO stream URLs, key IDs, key data, DRM, service keys or session
// tokens in replies. Single-mode (T21): the admin bot lives in
// nca_private_admin_bot.mjs; this handler refuses admin mode.
export const VIEWER_SITE = "https://nyeinchanaung75299-eng.github.io/football-stream-app/";
export const ADMIN_SITE = VIEWER_SITE + "admin/";
export const VIEWER_INLINE_MENU = {
  inline_keyboard: [
    [{ text: "⚽ Today", callback_data: "/today" }, { text: "🔴 Live", callback_data: "/live" }],
    [{ text: "📅 Schedule", callback_data: "/schedule" }, { text: "📺 Channels", callback_data: "/channels" }],
    [{ text: "🔔 My reminders", callback_data: "/reminders" }, { text: "📦 Viewer APK", callback_data: "/apk" }],
    [{ text: "🛠️ Build status", callback_data: "/build" }],
    [{ text: "Open Viewer", url: VIEWER_SITE }],
  ],
};

const reply = (body, status = 200) =>
  Response.json(body, { status, headers: { "Cache-Control": "no-store" } });
const text = safeText;
const dateInMyanmar = (iso) => {
  const date = new Date(iso);
  return Number.isNaN(date.valueOf()) ? "Time unavailable" :
    new Intl.DateTimeFormat("en-GB", {
      timeZone: "Asia/Yangon", day: "2-digit", month: "short",
      hour: "2-digit", minute: "2-digit", hour12: true,
    }).format(date) + " MMT";
};
const myanmarDay = (date) => new Date(date.getTime() + 390 * 60000).toISOString().slice(0, 10);

export function createTelegramHandler({ mode, env, fetcher = fetch, clock = () => new Date() }) {
  if (mode !== "viewer") throw new Error("Viewer handler only supports viewer mode");
  const features = createViewerFeatures({env, fetcher, clock, site:VIEWER_SITE});
  const botUsername = (env.TG_VIEWER_BOT_USERNAME || "NCAFootballViewer_bot").toLowerCase();

  async function telegram(method, token, body) {
    const response = await telegramApiFetch(fetcher, token, method, {
      method: "POST", headers: { "Content-Type": "application/json" },
      body: JSON.stringify(body),
      signal: AbortSignal.timeout(10000),
    });
    if (!response.ok) { await response.body?.cancel().catch(() => {}); throw new Error("Telegram API unavailable"); }
    const data = await readLimitedJson(response, { limit: 262144, fallback: null });
    if (data?.ok !== true) throw new Error("Telegram rejected message");
  }
  async function database(path) {
    const url = (env.SUPABASE_URL || "").replace(/\/+$/, "") + "/rest/v1/" + path;
    const response = await fetcher(url, {
      headers: {
        apikey: env.SUPABASE_SERVICE_ROLE_KEY,
        Authorization: "Bearer " + env.SUPABASE_SERVICE_ROLE_KEY,
        Accept: "application/json",
      },
      signal: AbortSignal.timeout(10000),
    });
    if (!response.ok) { await response.body?.cancel().catch(() => {}); throw new Error("Database metadata unavailable"); }
    const rows = JSON.parse(new TextDecoder().decode(
      await readLimitedBytes(response, { limit: 2 * 1024 * 1024 })));
    if (!Array.isArray(rows)) throw new Error("Invalid database metadata");
    return rows;
  }
  let channelCache = null, channelInflight = null;
  let buildsCache = null, buildsInflight = null;
  const matchesCache = new Map(); // T4: 30s cache + single-flight per query
  async function matches(command, page=0) {
    const key = command + ":" + page;
    const cached = matchesCache.get(key);
    if (cached && Date.now() - cached.at < 30000) return cached.value;
    if (cached?.inflight) return cached.inflight;
    const inflight = matchesOnce(command, page).then(value => {
      matchesCache.set(key, { at: Date.now(), value });
      return value;
    }).catch(error => { matchesCache.delete(key); throw error; });
    matchesCache.set(key, { at: 0, inflight });
    if (matchesCache.size > 64) matchesCache.delete(matchesCache.keys().next().value);
    return inflight;
  }
  async function matchesOnce(command, page=0) {
    const today = myanmarDay(clock()), now = clock().valueOf();
    const start = command === '/today' ? new Date(today+'T00:00:00+06:30').toISOString()
      : new Date(command === '/live' ? now-8*3600000 : now).toISOString();
    const end = command === '/today' ? new Date(new Date(start).valueOf()+86400000).toISOString()
      : new Date(now+7*86400000).toISOString();
    const data = await database("matches?select=id,league,home_team,away_team,kickoff_at,is_live" +
      "&is_active=eq.true&is_featured=eq.true&publish_state=eq.published&deleted_at=is.null" +
      '&is_finished=eq.false&and=(kickoff_at.gte.'+start+',kickoff_at.lt.'+end+')'+
      (command === '/live' ? '&is_live=eq.true' : '') +
      '&order=kickoff_at.asc&limit=10&offset='+(page*9));
    const items = data.filter(m => {
      const t = new Date(m.kickoff_at).valueOf();
      if (!Number.isFinite(t)) return false;
      if (command === "/live") return m.is_live === true;
      if (command === "/today") return myanmarDay(new Date(t)) === today;
      return t >= now && t <= now + 7 * 86400000;
    }).slice(0, 9);
    if (!items.length) return {text:command === "/live" ?
      "No verified live football matches right now." : "No published football matches for this selection."};
    const message = (command === "/live" ? "🔴 LIVE FOOTBALL" : command === "/today" ? "⚽ TODAY'S FOOTBALL" : "📅 UPCOMING FOOTBALL") +
      "\n" + items.map(m => text(m.home_team, 50) + " vs " + text(m.away_team, 50) +
        "\n" + text(m.league, 70) + " • " + dateInMyanmar(m.kickoff_at)).join("\n\n") +
      "\n\nWatch on NCA: " + VIEWER_SITE;
    const buttons=items.filter(m=>/^[a-f0-9-]{36}$/i.test(m.id||'')).map(m=>[
      {text:'Watch '+text(m.home_team,25),url:VIEWER_SITE+'?match='+m.id},
      {text:'🔔 Remind me',callback_data:'remind:'+m.id},
    ]);
    const nav=[];
    if(page>0)nav.push({text:'Previous',callback_data:'feed:'+command.slice(1)+':'+(page-1)});
    if(data.length>9)nav.push({text:'Next',callback_data:'feed:'+command.slice(1)+':'+(page+1)});
    if(nav.length)buttons.push(nav);
    return {text:message,keyboard:{inline_keyboard:buttons}};
  }
  async function channelList() {
    // 60s cache + single-flight, paginated to exhaustion (B2-27).
    if (!channelCache || Date.now() - channelCache.at >= 60000) {
      if (!channelInflight) {
        channelInflight = (async () => {
          const rows = [];
          for (let offset = 0; offset < 5000; offset += 500) {
            const page = await database("channels?select=id,name,category,epg_id,epg_source" +
              "&is_active=eq.true&order=name.asc,id.asc&limit=500&offset=" + offset);
            rows.push(...page);
            if (page.length < 500) break;
          }
          channelCache = { at: Date.now(), rows };
          return rows;
        })().finally(() => { channelInflight = null; });
      }
      await channelInflight;
    }
    return channelCache.rows;
  }
  async function builds() {
    if (buildsCache && Date.now() - buildsCache.at < 120000) return buildsCache.text;
    if (buildsInflight) return buildsInflight;
    buildsInflight = buildsOnce().then(value => {
      buildsCache = { at: Date.now(), text: value }; return value;
    }).finally(() => { buildsInflight = null; });
    return buildsInflight;
  }
  async function buildsOnce() {
    const response = await fetcher("https://api.github.com/repos/nyeinchanaung75299-eng/football-stream-app/actions/runs?branch=main&per_page=20", {
      headers: { Accept: "application/vnd.github+json", "User-Agent": "NCA-Telegram-Viewer" },
      signal: AbortSignal.timeout(8000),
    });
    if (!response.ok) { await response.body?.cancel().catch(() => {}); throw new Error("GitHub build status unavailable"); }
    const json = await readLimitedJson(response, { limit: 1024 * 1024, fallback: null });
    if (!json) throw new Error("GitHub build status unavailable");
    const recent = (json.workflow_runs || []).filter(r =>
      ["Build and Deploy Web Viewer", "Build Android V9.8 APKs"].includes(r.name)).slice(0, 2);
    if (!recent.length) return "No recent tracked Web/APK runs.";
    // Build run URL is a known GitHub link, not free-text DB data (T33).
    return "🛠️ NCA BUILDS\n" + recent.map(r => text(r.name, 55) + ": " +
      text(r.conclusion || r.status, 25) + "\n" +
      String(r.html_url || "").replace(/[^\x21-\x7e]/g, "").slice(0, 190)).join("\n\n");
  }
  async function handle(req) {
    if (req.method !== "POST") return reply({ error: "Method not allowed" }, 405);
    if (req.headers.has('x-nca-viewer-pulse-key')) return features.pulse(req);
    const token = env.TG_VIEWER_BOT_TOKEN;
    const secret = env.TG_VIEWER_WEBHOOK_SECRET;
    if (!token || !secret || !env.SUPABASE_URL || !env.SUPABASE_SERVICE_ROLE_KEY) {
      return reply({ error: "Bot not configured" }, 503);
    }
    // T11: shared constant-time compare + failed-attempt throttle; T31:
    // previous secret accepted during rotation.
    if (!secretAttemptAllowed('viewer-webhook', req)) {
      return reply({ error: "Too many attempts" }, 429);
    }
    const provided = req.headers.get("X-Telegram-Bot-Api-Secret-Token");
    if (!await sameSecret(provided, secret) &&
        !(env.TG_VIEWER_WEBHOOK_SECRET_PREV &&
          await sameSecret(provided, env.TG_VIEWER_WEBHOOK_SECRET_PREV))) {
      noteSecretFailure('viewer-webhook', req);
      return reply({ error: "Invalid webhook" }, 401);
    }
    const update = await readLimitedJson(req, { limit: 262144, fallback: null });
    if (!update || typeof update !== "object") return reply({ error: "Bad update" }, 400);
    // T25: block/unblock cleanup. Blocked => mark reminders blocked (kept);
    // unblocked => clear the mark.
    if (update.my_chat_member?.chat?.id) {
      const chatId = update.my_chat_member.chat.id;
      const status = update.my_chat_member.new_chat_member?.status;
      if (Number.isSafeInteger(chatId) && (status === 'kicked' || status === 'left' ||
          status === 'member')) {
        const patch = status === 'member'
          ? { blocked_at: null } : { blocked_at: clock().toISOString() };
        await databasePatch('nca_viewer_reminders?chat_id=eq.' + chatId +
          '&delivered_at=is.null', patch).catch(() => {});
      }
      return reply({ ok: true });
    }
    const callback = update.callback_query;
    const message = callback?.message || update.message;
    const from = callback?.from || update.message?.from;
    const chat = message?.chat;
    if (!chat || !from || !Number.isSafeInteger(chat.id) || !Number.isSafeInteger(from.id)) return reply({ ok: true });
    const raw = String(callback ? callback.data || "" : message.text || "").trim();
    const commandToken = raw.split(/\s+/)[0];
    const cmd = commandToken.split("@")[0].toLowerCase();
    // T25: /today@OtherBot must not trigger this bot.
    const addressedTo = commandToken.split("@")[1]?.toLowerCase();
    if (addressedTo && addressedTo !== botUsername) return reply({ ok: true });
    const lang = String(from.language_code || '').toLowerCase().startsWith('my') ? 'my' : 'en';
    const t = viewerStrings(lang);
    // T4: per-chat bucket, stricter group bucket, global bucket, and a
    // stricter /build bucket (GitHub quota). One slow-down reply per
    // window, then silent drop.
    const limited =
      !allowRate("telegram-viewer", String(chat.id), 30) ||
      (chat.type !== 'private' && !allowRate("telegram-viewer-group", String(chat.id), 10)) ||
      !allowRate("telegram-viewer-global", "all", 600) ||
      (cmd === '/build' && !allowRate("telegram-viewer-build", String(chat.id), 3, 300000));
    if (limited) {
      if (allowRate("telegram-viewer-notice", String(chat.id), 1)) {
        await telegram("sendMessage", token, {
          chat_id: chat.id,
          text: lang === 'my' ? "ခဏစောင့်ပါ၊ မကြာခင် ထပ်ကြိုးစားပါ။"
                              : "Slow down a little — please try again in a minute.",
        }).catch(() => {});
      }
      return reply({ ok: true, rate_limited: true });
    }
    // T25: an expired callback must not kill the command.
    if (callback && callback.id) {
      await telegram("answerCallbackQuery", token,
        { callback_query_id: callback.id }).catch(() => {});
    }
    let responseText, keyboard, documentSent = false;
    try {
      const featureRaw=raw.replace(/^\/start\s+report_/, 'report:');
      const feature = chat.type==='private' ? await features.handle(featureRaw,chat.id,lang) : null;
      const feed=raw.match(/^feed:(today|live|schedule):(\d{1,4})$/);
      if(feature) {
        responseText=feature.text;keyboard=feature.keyboard;
      } else if (["/today", "/live", "/schedule"].includes(cmd) || feed) {
        const result=await matches(feed?'/'+feed[1]:cmd,feed?Number(feed[2]):0);
        responseText=result.text;keyboard=result.keyboard;
      } else if (cmd === "/channels") {
        const rows = await channelList();
        responseText = "📺 NCA active channels: " + rows.length +
          "\nView EPG and authorized playback in the NCA website:\n" + VIEWER_SITE;
      } else if (cmd === "/build") {
        responseText = await builds();
      } else if (cmd === "/apk" || cmd === "/download") {
        if (chat.type !== "private" || String(chat.id) !== String(from.id)) {
          responseText = "📦 Open a private chat with @NCAFootballViewer_bot and send /apk to receive the Viewer file.";
        } else {
          await sendTelegramReleaseApk({ kind: "viewer", chatId: chat.id, token, fetcher, env });
          documentSent = true;
        }
      } else {
        // T29/T30: help generated from the command registry.
        const commands = BOT_COMMANDS.viewer.map(c => "/" + c.command).join(" ");
        responseText = lang === 'my'
          ? "⚽ NCA FOOTBALL VIEWER\nအောက်က tool တစ်ခုကို ရွေးပါ။\n" + commands +
            "\nပွဲအတွက် Remind me ကို နှိပ်ရင် kickoff မတိုင်ခင် သတိပေးပါမယ်။"
          : "⚽ NCA FOOTBALL VIEWER\nChoose a tool below, or use the Telegram /commands menu.\n" +
            commands +
            "\nChoose Remind me on a match for an optional kickoff reminder. /menu opens these buttons again.";
        keyboard = VIEWER_INLINE_MENU;
      }
    } catch (error) {
      responseText = error instanceof ReleaseDeliveryError && error.code === "cooldown"
        ? "📦 Your APK was just sent. Please wait a couple of minutes before requesting it again."
        : error instanceof ReleaseDeliveryError
        ? "📦 APK delivery unavailable (" + error.code + "). The bot did not send an unverified file. Try /apk again later."
        : t.tryLater;
    }
    if (documentSent) return reply({ ok: true });
    // T3: reply-send failure must not force a dedup retry that re-runs a
    // mutation; log and acknowledge (user can tap again).
    await telegram("sendMessage", token, {
      chat_id: chat.id, text: responseText.slice(0, 3900),
      disable_web_page_preview: true,
      ...(keyboard ? { reply_markup: keyboard } : {}),
    }).catch(() => {
      console.error(JSON.stringify({event:'viewer_reply_send_failed'}));
    });
    return reply({ ok: true });
  }
  async function databasePatch(path, body) {
    const response = await fetcher(
      (env.SUPABASE_URL || "").replace(/\/+$/, "") + "/rest/v1/" + path, {
        method: "PATCH",
        headers: { apikey: env.SUPABASE_SERVICE_ROLE_KEY,
          Authorization: "Bearer " + env.SUPABASE_SERVICE_ROLE_KEY,
          "Content-Type": "application/json", Prefer: "return=minimal" },
        body: JSON.stringify(body),
        signal: AbortSignal.timeout(8000),
      });
    await response.body?.cancel().catch(() => {});
    if (!response.ok) throw new Error("Database update failed");
  }
  return withTelegramUpdateDedup(handle, {mode, env, fetcher});
}
