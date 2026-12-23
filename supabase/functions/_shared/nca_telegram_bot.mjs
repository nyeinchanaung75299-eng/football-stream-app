import { withTelegramUpdateDedup, claimChatMemberUpdate } from './telegram_update_dedup.mjs';
import { createViewerFeatures, viewerStrings, normalizeTeam } from './viewer_bot_features.mjs';
import { sendTelegramReleaseApk, ReleaseDeliveryError } from './telegram_apk_delivery.mjs';
import { readLimitedJson, readLimitedBytes } from './limited_body.mjs';
import { allowRate } from './rate_limit.mjs';
import { sameSecret, secretAttemptAllowed, noteSecretFailure } from './secret_compare.mjs';
import { telegramSend } from './telegram_api.mjs';
import { dateInMyanmar, myanmarDay, truncateGraphemes, prevSecretActive, databaseCount as sharedDatabaseCount } from './telegram_shared.mjs';
import { safeText } from './telegram_text.mjs';
import { BOT_COMMANDS, BOT_COMMAND_ALIASES } from './telegram_bot_commands.mjs';
import { VIEWER_SITE } from './telegram_constants.mjs';
import { telegramBuildsText } from './telegram_builds.mjs';
import { createUsernameResolver } from './telegram_username.mjs';
export { VIEWER_SITE };
// NCA Viewer Telegram bot: private webhook commands backed by safe Supabase
// metadata. NO stream URLs, key IDs, key data, DRM, service keys or session
// tokens in replies. Single-mode (T21): the admin bot lives in
// nca_private_admin_bot.mjs; this handler refuses admin mode.
// NEW-T5/#97: menu labels follow the chat language.
export function viewerInlineMenu(lang = 'en') {
  const my = lang === 'my';
  return {
    inline_keyboard: [
      [{ text: my ? "⚽ ယနေ့ပွဲများ" : "⚽ Today", callback_data: "/today" },
       { text: my ? "🔴 Live ပွဲများ" : "🔴 Live", callback_data: "/live" }],
      [{ text: my ? "📅 အချိန်ဇယား" : "📅 Schedule", callback_data: "/schedule" },
       { text: my ? "📺 Channel များ" : "📺 Channels", callback_data: "/channels" }],
      [{ text: my ? "🔔 သတိပေးချက်များ" : "🔔 My reminders", callback_data: "/reminders" },
       { text: my ? "⭐ ကြိုက်သောအသင်း" : "⭐ Favorites", callback_data: "/favs" }],
      [{ text: "📦 Viewer APK", callback_data: "/apk" },
       { text: my ? "🛠️ Build အခြေအနေ" : "🛠️ Build status", callback_data: "/build" }],
      [{ text: my ? "Viewer ဖွင့်ရန်" : "Open Viewer", url: VIEWER_SITE }],
    ],
  };
}

const reply = (body, status = 200) =>
  Response.json(body, { status, headers: { "Cache-Control": "no-store" } });
const text = safeText;

export function createTelegramHandler({ mode, env, fetcher = fetch, clock = () => new Date(), background = null }) {
  if (mode !== "viewer") throw new Error("Viewer handler only supports viewer mode");
  const features = createViewerFeatures({env, fetcher, clock, site:VIEWER_SITE});
  let resolvedUsername = String(env.TG_VIEWER_BOT_USERNAME || "NCAFootballViewer_bot").toLowerCase();
  const botUsername = createUsernameResolver({
    envValue: env.TG_VIEWER_BOT_USERNAME, fallback: "NCAFootballViewer_bot",
    token: env.TG_VIEWER_BOT_TOKEN, fetcher,
  });

  const telegram = (method, token, body) =>
    telegramSend(fetcher, token, method, body, readLimitedJson);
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
  const databaseCount = (path) => sharedDatabaseCount(fetcher, env, path);
  let channelCountCache = null;
  const matchesCache = new Map(); // T4: 30s cache + single-flight per query
  async function matches(command, page=0, lang='en', isPrivate=true) {
    const key = command + ":" + page + ":" + lang + ":" + (isPrivate ? 'p' : 'g');
    const cached = matchesCache.get(key);
    if (cached && Date.now() - cached.at < 30000) return cached.value;
    if (cached?.inflight) return cached.inflight;
    const inflight = matchesOnce(command, page, lang, isPrivate).then(value => {
      matchesCache.set(key, { at: Date.now(), value });
      return value;
    }).catch(error => { matchesCache.delete(key); throw error; });
    matchesCache.set(key, { at: 0, inflight });
    if (matchesCache.size > 64) matchesCache.delete(matchesCache.keys().next().value);
    return inflight;
  }
  async function matchesOnce(command, page=0, lang='en', isPrivate=true) {
    const today = myanmarDay(clock()), now = clock().valueOf();
    const start = command === '/today' ? new Date(today+'T00:00:00+06:30').toISOString()
      : new Date(command === '/live' ? now-24*3600000 : now).toISOString();
    const end = command === '/today' ? new Date(new Date(start).valueOf()+86400000).toISOString()
      : new Date(now+7*86400000).toISOString();
    // T3-25: /today includes finished matches (with score); /live is
    // status-based with a 24h stale cap, not an 8h kickoff window.
    const data = await database("matches?select=id,league,home_team,away_team,kickoff_at,is_live,is_finished,home_score,away_score,status_short" +
      "&is_active=eq.true&is_featured=eq.true&publish_state=eq.published&deleted_at=is.null" +
      (command === '/today' ? '' : '&is_finished=eq.false') +
      '&and=(kickoff_at.gte.'+start+',kickoff_at.lt.'+end+')'+
      (command === '/live' ? '&is_live=eq.true' : '') +
      '&order=kickoff_at.asc&limit=25&offset='+(page*9));
    const items = data.filter(m => {
      const t = new Date(m.kickoff_at).valueOf();
      if (!Number.isFinite(t)) return false;
      if (command === "/live") return m.is_live === true;
      if (command === "/today") return myanmarDay(new Date(t)) === today;
      return t >= now && t <= now + 7 * 86400000;
    });
    const pageItems = items.slice(0, 9);
    const my = lang === 'my';
    if (!pageItems.length) return {text:command === "/live" ?
      (my ? "ယခု live ပွဲ မရှိသေးပါ။" : "No verified live football matches right now.")
      : (my ? "ဤရွေးချယ်မှုအတွက် ပွဲ မရှိသေးပါ။" : "No published football matches for this selection.")};
    const heading = command === "/live" ? (my ? "🔴 LIVE ပွဲများ" : "🔴 LIVE FOOTBALL")
      : command === "/today" ? (my ? "⚽ ယနေ့ပွဲများ" : "⚽ TODAY'S FOOTBALL")
      : (my ? "📅 လာမည့်ပွဲများ" : "📅 UPCOMING FOOTBALL");
    const message = heading +
      "\n" + pageItems.map(m => text(m.home_team, 50) + " vs " + text(m.away_team, 50) +
        (m.is_finished ? "  " + String(m.home_score ?? "-") + "-" + String(m.away_score ?? "-") +
          " (" + (my ? "ပြီးဆုံး" : "FT") + ")"
          : m.is_live ? "  🔴 " + String(m.home_score ?? "-") + "-" + String(m.away_score ?? "-") : "") +
        "\n" + text(m.league, 70) + " • " + dateInMyanmar(m.kickoff_at)).join("\n\n") +
      "\n\n" + (my ? "NCA တွင် ကြည့်ရန်: " : "Watch on NCA: ") + VIEWER_SITE;
    const buttons=matchButtons(pageItems,my,isPrivate);
    const nav=[];
    if(page>0)nav.push({text:my?'⬅️ အရင်':'Previous',callback_data:'feed:'+command.slice(1)+':'+(page-1)});
    if(items.length>9 || data.length===25)nav.push({text:my?'နောက် ➡️':'Next',callback_data:'feed:'+command.slice(1)+':'+(page+1)});
    if(nav.length)buttons.push(nav);
    return {text:message,keyboard:{inline_keyboard:buttons}};
  }
  async function channelCount() {
    if (channelCountCache && Date.now() - channelCountCache.at < 60000)
      return channelCountCache.count;
    const count = await databaseCount(
      "channels?select=id&is_active=eq.true&limit=1");
    channelCountCache = { at: Date.now(), count };
    return count;
  }
  function matchButtons(pageItems, my, isPrivate) {
    // T3-20: Remind only works in private chat; in groups link to the bot.
    return pageItems.filter(m=>/^[a-f0-9-]{36}$/i.test(m.id||'')).map(m=>[
      {text:(my?'ကြည့်ရန် ':'Watch ')+text(m.home_team,25),url:VIEWER_SITE+'?match='+m.id},
      ...(m.is_finished ? [] : isPrivate
        ? [{text:my?'🔔 သတိပေးပါ':'🔔 Remind me',callback_data:'remind:'+m.id}]
        : [{text:my?'🔔 Private တွင် သတိပေးရန်':'🔔 Remind in private chat',
            url:'https://t.me/'+resolvedUsername+'?start=remind_'+m.id}]),
    ]);
  }
  // #97: one 30s-cached live+upcoming dataset backs /search and
  // Telegram inline search, so typing in inline mode cannot fan out
  // into a database query per keystroke.
  let searchCache = null;
  async function searchDataset() {
    if (searchCache && Date.now() - searchCache.at < 30000)
      return searchCache.value;
    if (searchCache?.inflight) return searchCache.inflight;
    const now = clock().valueOf();
    const base = "matches?select=id,league,home_team,away_team,kickoff_at," +
      "is_live,is_finished,home_score,away_score" +
      "&is_active=eq.true&is_featured=eq.true&publish_state=eq.published" +
      "&deleted_at=is.null&is_finished=eq.false&order=kickoff_at.asc";
    const inflight = Promise.all([
      database(base + "&is_live=eq.true&kickoff_at=gte." +
        new Date(now - 24*3600000).toISOString() + "&limit=50"),
      database(base + "&and=(kickoff_at.gte." + new Date(now).toISOString() +
        ",kickoff_at.lte." + new Date(now + 7*86400000).toISOString() +
        ")&limit=150"),
    ]).then(([live, upcoming]) => {
      const byId = new Map();
      for (const m of [...live, ...upcoming])
        if (/^[a-f0-9-]{36}$/i.test(m.id || '')) byId.set(m.id, m);
      const value = [...byId.values()].sort((a, b) =>
        Number(b.is_live === true) - Number(a.is_live === true) ||
        Date.parse(a.kickoff_at) - Date.parse(b.kickoff_at));
      value.truncated = live.length >= 50 || upcoming.length >= 150;
      searchCache = { at: Date.now(), value };
      return value;
    }).catch(error => { searchCache = null; throw error; });
    searchCache = { at: 0, inflight };
    return inflight;
  }
  async function searchMatches(query) {
    const q = normalizeTeam(query);
    const all = await searchDataset();
    if (!q) return all;
    return all.filter(m => [m.home_team, m.away_team, m.league]
      .some(name => normalizeTeam(name).includes(q)));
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
        !(prevSecretActive(env, 'TG_VIEWER') &&
          await sameSecret(provided, env.TG_VIEWER_WEBHOOK_SECRET_PREV))) {
      noteSecretFailure('viewer-webhook', req);
      return reply({ error: "Invalid webhook" }, 401);
    }
    const update = await readLimitedJson(req, { limit: 262144, fallback: null });
    if (!update || typeof update !== "object") return reply({ error: "Bad update" }, 400);
    // #97 Telegram inline search: "@NCAFootballViewer_bot <team>" in
    // any chat. Requires BotFather /setinline (operator step, docs);
    // allowed_updates includes inline_query via Connect/register.
    if (update.inline_query?.id) {
      const iq = update.inline_query;
      const fromId = iq.from?.id;
      if (!Number.isSafeInteger(fromId)) return reply({ ok: true });
      if (!allowRate("telegram-viewer-inline", String(fromId), 30) ||
          !allowRate("telegram-viewer-inline-global", "all", 600))
        return reply({ ok: true, rate_limited: true });
      const my = String(iq.from?.language_code || '')
        .toLowerCase().startsWith('my');
      try {
        const offset = Math.min(1000, Math.max(0,
          Number.parseInt(iq.offset || "0", 10) || 0));
        const allFound = await searchMatches(String(iq.query || '').slice(0, 64));
        const found = allFound.slice(offset, offset + 10);
        await telegram("answerInlineQuery", token, {
          inline_query_id: iq.id, cache_time: 30, is_personal: true,
          switch_pm_text: my ? "Bot menu ဖွင့်ရန်" : "Open bot menu",
          switch_pm_parameter: "menu",
          ...(offset + found.length < allFound.length
            ? { next_offset: String(offset + found.length) } : {}),
          results: found.map(m => ({
            type: "article", id: m.id,
            title: text(m.home_team, 50) + " vs " + text(m.away_team, 50) +
              (m.is_live ? " 🔴" : ""),
            description: text(m.league, 60) + " • " +
              dateInMyanmar(m.kickoff_at),
            input_message_content: {
              message_text: (m.is_live ? "🔴 " : "⚽ ") +
                text(m.home_team, 50) + " vs " + text(m.away_team, 50) +
                "\n" + text(m.league, 70) + " • " +
                dateInMyanmar(m.kickoff_at) +
                "\n" + (my ? "NCA တွင် ကြည့်ရန်: " : "Watch on NCA: ") +
                VIEWER_SITE + "?match=" + m.id,
              disable_web_page_preview: true,
            },
            reply_markup: { inline_keyboard: [[
              { text: my ? "ကြည့်ရန်" : "Watch",
                url: VIEWER_SITE + "?match=" + m.id },
              { text: my ? "🔔 သတိပေးပါ" : "🔔 Remind me",
                url: "https://t.me/" + resolvedUsername + "?start=remind_" + m.id },
            ]] },
          })),
        });
      } catch (_) {
        console.error(JSON.stringify({event:'viewer_inline_query_failed'}));
      }
      return reply({ ok: true });
    }
    // T25: block/unblock cleanup. Blocked => mark reminders blocked (kept);
    // unblocked => clear the mark.
    if (update.my_chat_member?.chat?.id) {
      const chatId = update.my_chat_member.chat.id;
      const chatType = update.my_chat_member.chat.type;
      const status = update.my_chat_member.new_chat_member?.status;
      // T3-33: reminder rows are per private chat; never patch group ids.
      if (chatType === 'private' && Number.isSafeInteger(chatId) &&
          ['kicked','left','member','administrator'].includes(status) &&
          await claimChatMemberUpdate(env, fetcher, 'viewer', chatId,
            update.update_id)) {
        const patch = (status === 'member' || status === 'administrator')
          ? { blocked_at: null } : { blocked_at: clock().toISOString() };
        await databasePatch('nca_viewer_reminders?chat_id=eq.' + chatId +
          '&delivered_at=is.null', patch).catch(() => {});
      }
      return reply({ ok: true });
    }
    const callback = update.callback_query;
    const message = callback?.message || update.message || update.edited_message;
    const from = callback?.from || update.message?.from || update.edited_message?.from;
    const chat = message?.chat;
    if (!chat || !from || !Number.isSafeInteger(chat.id) || !Number.isSafeInteger(from.id)) return reply({ ok: true });
    const raw = String(callback ? callback.data || "" : message.text || message.caption || "").trim();
    const commandToken = raw.split(/\s+/)[0];
    const cmd = commandToken.split("@")[0].toLowerCase();
    // T25: /today@OtherBot must not trigger this bot.
    const addressedTo = commandToken.split("@")[1]?.toLowerCase();
    resolvedUsername = await botUsername(); // cached/negative-cached (T-9)
    if (addressedTo && addressedTo !== resolvedUsername) return reply({ ok: true });
    // T2-20: stale callback buttons (>7 days) get a refresh hint.
    if (callback && Number.isFinite(message?.date) &&
        Date.now() / 1000 - message.date > 7 * 86400 &&
        /^(?:remind|cancel|report|broken|brokenok|favadd|unfav):/.test(raw)) {
      await telegram("answerCallbackQuery", token,
        { callback_query_id: callback.id, show_alert: true,
          // T-31: stale-button hint in the viewer's language.
          text: String(from.language_code || '').toLowerCase().startsWith('my')
            ? "ဤ button ကြာနေပါပြီ။ /menu ပို့၍ အသစ်ရွေးပါ။"
            : "This button is old. Send /menu for fresh options." }).catch(() => {});
      return reply({ ok: true });
    }
    const lang = String(from.language_code || '').toLowerCase().startsWith('my') ? 'my' : 'en';
    const t = viewerStrings(lang);
    // T4: per-chat bucket, stricter group bucket, global bucket, and a
    // stricter /build bucket (GitHub quota). One slow-down reply per
    // window, then silent drop.
    const limited =
      !allowRate("telegram-viewer", String(chat.id), 30) ||
      (chat.type !== 'private' && !allowRate("telegram-viewer-group", String(chat.id), 10)) ||
      (chat.type !== 'private' && !allowRate("telegram-viewer-group-user",
        chat.id + ":" + from.id, 10)) ||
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
    const knownCommands = new Set([...BOT_COMMANDS.viewer.map(c => '/' + c.command),
      ...BOT_COMMAND_ALIASES.viewer]);
    const isCallbackAction = /^(?:remind|cancel|report|broken|brokenok|feed|reminders|favadd|unfav):/.test(raw) ||
      raw.startsWith('report:');
    // T3-20: non-command text gets a short private hint, group silence.
    if (!callback && !knownCommands.has(cmd) && !raw.startsWith('/start ')) {
      if (chat.type === 'private') {
        await telegram("sendMessage", token, { chat_id: chat.id,
          text: lang === 'my' ? "⚽ /menu ကို နှိပ်ပြီး tool ရွေးပါ။" : "⚽ Send /menu to choose a tool.",
          reply_markup: viewerInlineMenu(lang) }).catch(() => {});
      }
      return reply({ ok: true });
    }
    // T25/T3-37: expired callback must not kill the command; long ops
    // get a Working toast + chat action.
    const longOp = ['/apk','/download','/build','/channels'].includes(cmd) || isCallbackAction;
    if (callback && callback.id) {
      await telegram("answerCallbackQuery", token,
        { callback_query_id: callback.id,
          ...(longOp ? { text: lang === 'my' ? "လုပ်ဆောင်နေပါသည်…" : "Working…" } : {}) }
      ).catch(() => {});
    }
    if (longOp) {
      await telegram("sendChatAction", token, { chat_id: chat.id,
        action: (cmd === '/apk' || cmd === '/download') ? 'upload_document' : 'typing',
      }).catch(() => {});
    }
    let responseText, keyboard, documentSent = false;
    try {
      const featureRaw=raw.replace(/^\/start(?:@[A-Za-z0-9_]+)?\s+report_/i, 'report:')
        .replace(/^\/start(?:@[A-Za-z0-9_]+)?\s+remind_([0-9a-f-]{36})$/i, 'remind:$1');
      const feature = chat.type==='private' ? await features.handle(featureRaw,chat.id,lang)
        : (/^(?:remind|cancel|report|broken|brokenok|favadd|unfav):/.test(featureRaw) ||
           ['/reminders','/unsubscribe','/forgetme','/fav','/favs','/unfav'].includes(cmd))
          ? { text: lang === 'my'
              ? "🔔 ဤ feature ကို private chat တွင် သုံးပါ: https://t.me/" + resolvedUsername
              : "🔔 Please use this in a private chat: https://t.me/" + resolvedUsername }
          : null;
      const feed=raw.match(/^feed:(today|live|schedule):(\d{1,4})$/);
      if(feature) {
        responseText=feature.text;keyboard=feature.keyboard;
      } else if (["/today", "/live", "/schedule"].includes(cmd) || feed) {
        const result=await matches(feed?'/'+feed[1]:cmd,feed?Number(feed[2]):0,lang,chat.type==='private');
        responseText=result.text;keyboard=result.keyboard;
      } else if (cmd === "/search") {
        const query = raw.replace(/^\/search(?:@[A-Za-z0-9_]+)?/i, '').trim();
        if (!query) {
          responseText = lang === 'my'
            ? "🔎 ပွဲရှာရန်: /search <အသင်းအမည်> ပို့ပါ၊ ဥပမာ /search Arsenal\nBot ကို inline ဖြင့်လည်း ရှာနိုင်ပါသည်: @" + resolvedUsername + " Arsenal"
            : "🔎 Search matches: send /search <team>, e.g. /search Arsenal\nYou can also search inline in any chat: @" + resolvedUsername + " Arsenal";
        } else {
          const found = (await searchMatches(query.slice(0, 64))).slice(0, 9);
          const my = lang === 'my';
          if (!found.length) {
            responseText = my
              ? "🔎 \"" + text(query, 40) + "\" အတွက် လာမည့် ၇ ရက်အတွင်း ပွဲ မတွေ့ပါ။"
              : "🔎 No matches in the next 7 days for \"" + text(query, 40) + "\".";
          } else {
            responseText = (my ? "🔎 ရှာတွေ့သောပွဲများ" : "🔎 MATCH SEARCH") +
              "\n" + found.map(m => text(m.home_team, 50) + " vs " +
                text(m.away_team, 50) +
                (m.is_live ? "  🔴 " + String(m.home_score ?? "-") + "-" +
                  String(m.away_score ?? "-") : "") +
                "\n" + text(m.league, 70) + " • " +
                dateInMyanmar(m.kickoff_at)).join("\n\n");
            const dataset = await searchDataset().catch(() => null);
            if (dataset?.truncated)
              responseText += my
                ? "\n⚠️ ပွဲများနေသဖြင့် အချို့ပွဲများ မပါနိုင်ပါ။"
                : "\n⚠️ Many matches: some may not be listed.";
            keyboard = { inline_keyboard:
              matchButtons(found, my, chat.type === 'private') };
          }
        }
      } else if (cmd === "/channels") {
        const count = await channelCount();
        responseText = lang === 'my'
          ? "📺 NCA active channel: " + count + " ခု\nEPG နှင့် ကြည့်ရှုရန် NCA website:\n" + VIEWER_SITE
          : "📺 NCA active channels: " + count +
            "\nView EPG and authorized playback in the NCA website:\n" + VIEWER_SITE;
        keyboard = { inline_keyboard: [[
          { text: lang === 'my' ? "📺 Channel များ ကြည့်ရန်" : "📺 Browse channels", url: VIEWER_SITE },
          { text: lang === 'my' ? "🏠 Menu" : "🏠 Menu", callback_data: "/menu" },
        ]]};
      } else if (cmd === "/build") {
        responseText = await telegramBuildsText(fetcher, "NCA-Telegram-Viewer");
      } else if (cmd === "/apk" || cmd === "/download") {
        if (chat.type !== "private" || String(chat.id) !== String(from.id)) {
          responseText = lang === 'my'
            ? "📦 @" + resolvedUsername + " နှင့် private chat ဖွင့်ပြီး /apk ပို့ပါ။"
            : "📦 Open a private chat with @" + resolvedUsername + " and send /apk to receive the Viewer file.";
        } else if (background) {
          // T-7: ack webhook now; upload runs in waitUntil background.
          responseText = lang === 'my' ? "📦 APK ပို့နေပါသည်…" : "📦 Sending your APK…";
          background((async () => {
            try {
              await sendTelegramReleaseApk({ kind: "viewer", chatId: chat.id, token, fetcher, env, lang });
            } catch (error) {
              await telegram("sendMessage", token, { chat_id: chat.id,
                text: error instanceof ReleaseDeliveryError && error.code === "cooldown"
                  ? (lang === 'my' ? "📦 APK ပို့ပြီးသားဖြစ်သည်။ မိနစ်အနည်းငယ် စောင့်ပါ။" : "📦 Your APK was just sent. Please wait a couple of minutes.")
                  : (lang === 'my' ? "📦 APK ယခု ပို့၍မရပါ။ နောက်မှ /apk ထပ်ကြိုးစားပါ။" : "📦 APK delivery unavailable. Try /apk again later."),
              }).catch(() => {});
            }
          })());
        } else {
          await sendTelegramReleaseApk({ kind: "viewer", chatId: chat.id, token, fetcher, env, lang });
          documentSent = true;
        }
      } else {
        // T29/T30: help generated from the command registry.
        const commands = BOT_COMMANDS.viewer.map(c => "/" + c.command).join(" ");
        responseText = lang === 'my'
          ? "⚽ NCA FOOTBALL VIEWER\nအောက်က tool တစ်ခုကို ရွေးပါ။\n" + commands +
            "\n🔔 သတိပေးပါ ကို နှိပ်ရင် ပွဲမစမီ သတိပေးပါမယ်။ /fav <အသင်း> ဖြင့် ကြိုက်သောအသင်း သတိပေးချက် ထားနိုင်ပြီး /search <အသင်း> ဖြင့် ပွဲရှာနိုင်ပါသည်။"
          : "⚽ NCA FOOTBALL VIEWER\nChoose a tool below, or use the Telegram /commands menu.\n" +
            commands +
            "\nChoose Remind me on a match for an optional kickoff reminder, /fav <team> for favorite-team alerts, or /search <team> to find matches. /menu opens these buttons again.";
        keyboard = viewerInlineMenu(lang);
      }
    } catch (error) {
      responseText = error instanceof ReleaseDeliveryError && error.code === "cooldown"
        ? (lang === 'my' ? "📦 APK ပို့ပြီးသားဖြစ်သည်။ မိနစ်အနည်းငယ် စောင့်ပြီးမှ ထပ်တောင်းပါ။"
                         : "📦 Your APK was just sent. Please wait a couple of minutes before requesting it again.")
        : error instanceof ReleaseDeliveryError && error.code === "busy"
        ? (lang === 'my' ? "📦 ယခု အလုပ်များနေပါသည်။ တစ်မိနစ်ခန့်ကြာမှ ထပ်ကြိုးစားပါ။"
                         : "📦 APK delivery is busy right now. Try again in a minute.")
        : error instanceof ReleaseDeliveryError
        ? "📦 APK delivery unavailable (" + error.code + "). The bot did not send an unverified file. Try /apk again later."
        : t.tryLater;
    }
    if (documentSent) return reply({ ok: true });
    if (keyboard?.inline_keyboard &&
        !JSON.stringify(keyboard).includes('"/menu"') &&
        !['/start','/menu','/help'].includes(cmd)) {
      keyboard = { inline_keyboard: [...keyboard.inline_keyboard,
        [{ text: "🏠 Menu", callback_data: "/menu" }]] };
    }
    // T3: reply-send failure must not force a dedup retry that re-runs a
    // mutation; log and acknowledge (user can tap again).
    await telegram("sendMessage", token, {
      chat_id: chat.id, text: truncateGraphemes(responseText, 3900),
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
