import { sendProjectBackup, BackupDeliveryError } from './telegram_project_backup.mjs';
import { readLimitedJson, readLimitedBytes, readLimitedText } from './limited_body.mjs';
import { allowRate } from './rate_limit.mjs';
import { sameSecret, sameSecretDigest, secretAttemptAllowed, noteSecretFailure } from './secret_compare.mjs';
import { telegramSend } from './telegram_api.mjs';
import { dateInMyanmar, myanmarDay, truncateGraphemes, parseAdminIds, prevSecretActive, databaseCount as sharedDatabaseCount, createTtlCache } from './telegram_shared.mjs';
import { safeText } from './telegram_text.mjs';
import { BOT_COMMANDS, BOT_COMMAND_ALIASES } from './telegram_bot_commands.mjs';
import { VIEWER_SITE, ADMIN_SITE } from './telegram_constants.mjs';
import { telegramBuildsText } from './telegram_builds.mjs';
import { createUsernameResolver } from './telegram_username.mjs';
export { VIEWER_SITE, ADMIN_SITE };
import { probeStreamFirstChunk } from "./stream_probe.mjs";
import { withTelegramUpdateDedup, claimChatMemberUpdate } from './telegram_update_dedup.mjs';
import { sendTelegramReleaseApk, ReleaseDeliveryError } from './telegram_apk_delivery.mjs';
import { footballHighlights, checkHighlightLine } from './football_highlights.mjs';
// NCA Private Admin Telegram bot: private webhook commands backed by safe
// Supabase metadata. Single-mode (T21): viewer lives in nca_telegram_bot.mjs.
// NO stream URLs, key IDs, key data, DRM, service keys or session tokens in replies.
// Telegram inline keyboards stay on bot messages rather than occupying typing space.
// The legacy text labels remain recognized below for previously displayed buttons.
export const ADMIN_INLINE_MENU = {
  inline_keyboard: [
    [{text:"📺 Channels",callback_data:"/channels"},{text:"⚽ Fixtures",callback_data:"/matches"}],
    [{text:"📡 Monitoring",callback_data:"/monitor"},{text:"🔔 Alerts",callback_data:"/alerts"}],
    [{text:"🩺 Diagnostics",callback_data:"/diagnostics"},{text:"🧰 More tools",callback_data:"/tools"}],
    [{text:"📦 APK Downloads",callback_data:"/apk"},{text:"🗃 Source backup",callback_data:"/backup_source"}],
  ],
};
const ADMIN_APK_MENU = {
  inline_keyboard: [
    [{ text: "📱 Viewer APK", callback_data: "/apk_viewer" },
     { text: "🛡️ Admin APK", callback_data: "/apk_admin" }],
    [{ text: "🏠 Main menu", callback_data: "/menu" }],
  ],
};
const ADMIN_TOOLS_MENU = {
  inline_keyboard: [
    [{text:"🛠️ Manage",callback_data:"/manage"},{text:"📅 Broadcasts",callback_data:"/broadcasts"}],
    [{text:"🔎 Search",callback_data:"/search"},{text:"🟢 Health",callback_data:"/health"}],
    [{text:"⚽ Match readiness",callback_data:"/readiness"},{text:"🧪 Test bot",callback_data:"/testbot"}],
    [{text:"📊 Stats",callback_data:"/stats"},{text:"🧾 Logs",callback_data:"/logs"}],
    [{text:"🎬 Highlights",callback_data:"/highlights"}],
    [{text:'🚩 Viewer reports',callback_data:'/reports'},{text:'📋 Daily digest',callback_data:'/digest'}],
    [{text:"🔒 Security",callback_data:"/security"},{text:"🛠 Builds",callback_data:"/build"}],
    [{text:"🏠 Main menu",callback_data:"/start"}],
  ],
};
const ADMIN_BOTTOM_COMMANDS = {
  "📡 Auto Stream Monitoring": "/monitor",
  "🚨 Channel Error Alerts": "/alerts",
  "📺 Channel Details": "/channels",
  "🔎 Advanced Search": "/search",
  "📊 Database Statistics": "/stats",
  "⚽ Fixtures & Alerts": "/matches",
  "🛠 Channel Enable/Disable": "/manage",
  "🧾 Audit & Health History": "/logs",
  "🗃 Backup Status Report": "/backup",
  "🔒 Admin Security": "/security",
  "📅 Channel–Match Schedule": "/broadcasts",
  "🔗 Match–Channel Mapping": "/mapmatch",
  "📺 All Channels": "/channels",
  "📦 APK Downloads": "/apk",
  "🏠 Main Menu": "/start"
};


const reply = (body, status = 200) =>
  Response.json(body, { status, headers: { "Cache-Control": "no-store" } });
const text = safeText; // T33: redacts URLs/keys/tokens in free-text fields


export function createTelegramHandler({ mode, env, fetcher = fetch, clock = () => new Date(), background = null }) {
  if (mode !== "admin") throw new Error("Private admin handler only supports admin mode");
  const botUsername = createUsernameResolver({
    envValue: env.TG_ADMIN_BOT_USERNAME, fallback: "NCAPrivate_bot",
    token: env.TG_ADMIN_BOT_TOKEN, fetcher,
  });

  const telegram = (method, token, body) =>
    telegramSend(fetcher, token, method, body, readLimitedJson);
  async function database(path, env) {
    const url = (env.SUPABASE_URL || "").replace(/\/+$/, "") + "/rest/v1/" + path;
    const response = await fetcher(url, {
      signal: AbortSignal.timeout(7000),
      headers: {
        apikey: env.SUPABASE_SERVICE_ROLE_KEY,
        Authorization: "Bearer " + env.SUPABASE_SERVICE_ROLE_KEY,
        Accept: "application/json",
      },
    });
    if (!response.ok) { await response.body?.cancel().catch(() => {}); throw new Error("Database metadata unavailable"); }
    const rows = JSON.parse(new TextDecoder().decode(
      await readLimitedBytes(response, { limit: 4 * 1024 * 1024 })));
    if (!Array.isArray(rows)) throw new Error("Invalid database metadata");
    return rows;
  }
  // Only directly published, public MP4 video URLs. Never send landing
  // pages, HLS playlists, tokenized links, DRM media, or header-bound videos.
  // Independently check the first bytes before offering the copyable URL.
  // Five distinct matches per Telegram page. The callback cursor is a source
  // entry offset, so unknown/failed MP4 links cannot pin navigation to page 1.
  async function publicHighlightMp4Links(start = 0) {
    if (!Number.isSafeInteger(start) || start < 0 || start > 150) {
      return {responseText: 'Invalid Highlights page. Use /highlights to restart.'};
    }
    const available = [];
    let cursor = start, scanned = 0, hasNext = false;
    // Catalog entries are now lazy and paginated. Advance the source cursor,
    // including unsupported clips, rather than counting only playable results.
    while (scanned < 8 && available.length < 5) {
      const result = await footballHighlights({provider:'dasfootball', action:'catalog',
        offset:cursor, force:false}, {fetcher}); // T23: use the 5-min cache
      const entries=result.entries || [];
      if (!entries.length) break;
      const count=Math.min(5-available.length,8-scanned,entries.length);
      const batch=entries.slice(0,count);
      cursor+=count;scanned+=count;
      hasNext=result.has_more===true || count<entries.length;
      const checked=await Promise.all(batch.map(async item=>{
        try {
          const {entry}=await footballHighlights({provider:'dasfootball',action:'details',entry_id:item.id},{fetcher});
          const candidates=(entry.lines || []).filter(line=>{
            if (line.stream_type!=='mp4' || line.referer || line.origin || line.user_agent) return false;
            try {
              const url=new URL(line.stream_url);
              // T3-29: never forward a URL carrying credentials.
              return url.protocol==='https:' && !url.username && !url.password &&
                !url.search && !url.hash && /\.mp4$/i.test(url.pathname);
            } catch (_) { return false; }
          }).slice(0,3);
          const checks=await Promise.all(candidates.map(async line=>{
            // T2-23: details already probed; reuse link_check.
            const check=line.link_check || await checkHighlightLine(line,{fetcher});
            return check.status==='reachable'
              ? {title:text(entry.title || 'Football highlights',96),url:new URL(line.stream_url).href}
              : null;
          }));
          return checks.find(Boolean) || null;
        } catch (_) { /* Keep the cursor moving past unsupported media. */ }
        return null;
      }));
      available.push(...checked.filter(Boolean));
      if(!hasNext)break;
    }

    const heading = '🎬 FOOTBALL HIGHLIGHTS — DIRECT MP4';
    const listing = available.length
      ? available.map((item, i) => (i + 1) + '. ' + item.title +
          '\n' + item.url).join('\n\n') +
          '\n\nMP4 first bytes checked; full playback is not verified.' +
          '\nDo not forward these direct links.'
      : 'No verified public direct MP4 video URL on this page.';
    const keyboard = {inline_keyboard: [
      ...(hasNext ? [[{text:'➡️ Next 5',callback_data:'hl:' + cursor}]] : []),
      [{text:'🔄 First page',callback_data:'/highlights'},
       {text:'🧰 Tools',callback_data:'/tools'}],
    ]};
    return {responseText: heading + '\n' + listing, keyboard};
  }

  // Private Admin navigation: only safe, non-credential channel metadata is sent.
  const PAGE_SIZE = 8;
  function makePage(rows, page, prefix, title) {
    const totalPages = Math.max(1, Math.ceil(rows.length / PAGE_SIZE));
    const requested = /^\d{1,4}$/.test(String(page)) ? Number(page) : 0;
    const current = Math.min(Math.max(requested, 0), totalPages - 1);
    const inline_keyboard = rows.slice(current * PAGE_SIZE, (current + 1) * PAGE_SIZE)
      .map(row => [{ text: (row.is_active === false ? "⚪ (inactive) " : "") + text(row.name, 50), callback_data: "channel:" + row.id }]);
    const navigation = [];
    if (current > 0) navigation.push({ text: "⬅️ Previous", callback_data: prefix + ":" + (current - 1) });
    if (current + 1 < totalPages) navigation.push({ text: "Next ➡️", callback_data: prefix + ":" + (current + 1) });
    if (navigation.length) inline_keyboard.push(navigation);
    inline_keyboard.push([
      { text: "📁 Categories", callback_data: "/categories" },
      { text: "🏠 Main menu", callback_data: "/start" },
    ]);
    return {
      responseText: "📺 " + title + " (" + rows.length + ")\nPage " + (current + 1) +
        "/" + totalPages + "\nSelect a channel to view its details.",
      keyboard: { inline_keyboard },
    };
  }
  // T37: category callbacks carry a stable name hash, not a positional
  // index that shifts when the catalog changes between taps. Legacy
  // numeric callbacks from old messages still resolve by index.
  function categoryHash(name) {
    // T2-21: 64-bit FNV-1a (collision-resistant enough for callbacks).
    let hash = 14695981039346656037n;
    for (const ch of String(name)) {
      hash ^= BigInt(ch.codePointAt(0));
      hash = (hash * 1099511628211n) & 0xffffffffffffffffn;
    }
    return hash.toString(16).padStart(16, "0");
  }
  function legacyCategoryHash(name) {
    let hash = 5381;
    for (const ch of String(name)) hash = ((hash << 5) + hash + ch.codePointAt(0)) >>> 0;
    return hash.toString(36);
  }
  function groupCategories(rows) {
    const groups = new Map();
    for (const row of rows) {
      const category = String(row.category || "Other").trim() || "Other";
      groups.set(category, (groups.get(category) || 0) + 1);
    }
    return [...groups.entries()].sort((a, b) => a[0].localeCompare(b[0]));
  }
  function makeCategoryPage(rows, page) {
    const groups = groupCategories(rows);
    const totalPages = Math.max(1, Math.ceil(groups.length / PAGE_SIZE));
    const requested = /^\d{1,4}$/.test(String(page)) ? Number(page) : 0;
    const current = Math.min(Math.max(requested, 0), totalPages - 1);
    const inline_keyboard = groups.slice(current * PAGE_SIZE, (current + 1) * PAGE_SIZE)
      .map(([name, count], index) => [{
        text: text(name, 42) + " (" + count + ")",
        callback_data: "cat:" + categoryHash(name) + ":0",
      }]);
    const navigation = [];
    if (current > 0) navigation.push({ text: "⬅️ Previous", callback_data: "cats:" + (current - 1) });
    if (current + 1 < totalPages) navigation.push({ text: "Next ➡️", callback_data: "cats:" + (current + 1) });
    if (navigation.length) inline_keyboard.push(navigation);
    inline_keyboard.push([{ text: "📺 All Channels", callback_data: "/channels" },
      { text: "🏠 Main menu", callback_data: "/start" }]);
    return {
      responseText: "📁 Categories (" + groups.length + ")\nPage " + (current + 1) + "/" +
        totalPages + "\nChoose a category.",
      keyboard: { inline_keyboard },
    };
  }
  const searchQueries = new Map(); // token -> {query, at}; in-isolate cache
  async function searchToken(query) {
    const bytes = new TextEncoder().encode(query);
    if (!bytes.length || bytes.length > 64) return null;
    const token = crypto.randomUUID().replace(/-/g, "").slice(0, 24);
    searchQueries.set(token, { query, at: Date.now() });
    while (searchQueries.size > 512)
      searchQueries.delete(searchQueries.keys().next().value);
    // T3-11: DB-backed so Next works across isolates/cold starts and
    // Myanmar queries up to 64 bytes fit. Pre-migration: cache only.
    try {
      // T2-27: store base64url-encoded, never plaintext query in DB.
      const encoded = btoa(String.fromCharCode(...bytes))
        .replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
      await writeDb("nca_bot_search_tokens?expires_at=lt." +
        encodeURIComponent(new Date().toISOString()), "DELETE").catch(() => {});
      await writeDb("nca_bot_search_tokens?on_conflict=token", "POST", {
        token, query: encoded.slice(0, 128),
        expires_at: new Date(Date.now() + 600000).toISOString(),
      });
    } catch (_) { /* in-isolate cache still serves this isolate */ }
    return token;
  }
  async function decodeSearchToken(token) {
    const hit = searchQueries.get(token);
    if (hit && Date.now() - hit.at < 600000) return hit.query;
    try {
      const rows = await database(
        "nca_bot_search_tokens?select=query,expires_at&token=eq." +
        encodeURIComponent(token) + "&limit=1", env);
      if (rows.length && Date.parse(rows[0].expires_at) > Date.now()) {
        const stored = String(rows[0].query || "");
        if (/^[A-Za-z0-9_-]+$/.test(stored)) {
          try {
            const b64 = stored.replace(/-/g, "+").replace(/_/g, "/");
            const bin = atob(b64 + "=".repeat((4 - b64.length % 4) % 4));
            return new TextDecoder().decode(
              Uint8Array.from(bin, c => c.charCodeAt(0)));
          } catch (_) { return null; }
        }
        return stored; // legacy plaintext row (pre-fix, expires in 10m)
      }
    } catch (_) { /* expired below */ }
    return null; // caller shows "search expired", never a guessed query
  }
  async function databaseAll(path, env, maxRows = 5000) {
    const separator = path.includes("?") ? "&" : "?";
    // T-26: fetch maxRows+1 sequentially, stop at first short page;
    // truncated only when a row beyond maxRows actually exists.
    const rows = [];
    for (let offset = 0; offset <= maxRows; offset += 500) {
      const limit = Math.min(500, maxRows + 1 - offset);
      const page = await database(
        path + separator + "limit=" + limit + "&offset=" + offset, env);
      rows.push(...page);
      if (page.length < limit) break;
    }
    rows.truncated = rows.length > maxRows;
    if (rows.truncated) {
      rows.length = maxRows;
      console.error(JSON.stringify({event:'telegram_database_all_truncated',maxRows}));
    }
    return rows;
  }
  const databaseCount = (path) => sharedDatabaseCount(fetcher, env, path);
  // T3-7: 60s cache for whole-table reads; mutations invalidate.
  const tableCache = createTtlCache(60000);
  async function cachedTable(key, loader) {
    const hit = tableCache.get(key);
    if (hit?.value !== undefined) return hit.value;
    if (hit?.inflight) return hit.inflight;
    const inflight = loader().then((value) => {
      tableCache.set(key, value); return value;
    }).catch((error) => { tableCache.delete(key); throw error; });
    tableCache.setInflight(key, inflight);
    return inflight;
  }
  function invalidateTables(...keys) {
    for (const key of keys) tableCache.delete(key);
    channelCache = null;
  }
  let channelCache = null, channelInflight = null;
  async function channelList(env, onlyBein) {
    if (!channelCache || Date.now() - channelCache.at >= 60000) {
      if (!channelInflight) {
        channelInflight = databaseAll("channels?select=id,name,category,epg_id,epg_source,is_active" +
          "&order=is_active.desc,name.asc,id.asc", env)
          .then(rows => { channelCache = { at: Date.now(), rows }; return rows; })
          .finally(() => { channelInflight = null; });
      }
      await channelInflight;
    }
    const rows = channelCache.rows;
    return onlyBein ? rows.filter(r => /bein/i.test(r.name || "") || /bein/i.test(r.category || "")) : rows;
  }
  async function channelDetails(id, env) {
    if (!/^[0-9a-f-]{36}$/i.test(id)) return "Invalid channel selection.";
    const rows = await database("channels?select=id,name,category,epg_id,epg_source,is_active" +
      "&id=eq." + encodeURIComponent(id) + "&limit=1", env);
    if (!rows.length) return "Channel not found.";
    // Never retrieve stream_url, key_id, key_data, or session credentials in Telegram.
    const [lines, totalLines] = await Promise.all([
      database("channel_lines?select=label,stream_type,health_status,last_checked_at" +
        "&is_active=eq.true&channel_id=eq." + encodeURIComponent(id) +
        "&order=sort_order.asc,id.asc&limit=20", env),
      databaseCount("channel_lines?select=id&is_active=eq.true&channel_id=eq." +
        encodeURIComponent(id) + "&limit=1").catch(() => null),
    ]);
    const channel = rows[0];
    const ageMin = (iso) => {
      const at = Date.parse(iso);
      return Number.isFinite(at) ? Math.max(0, Math.round((clock().getTime() - at) / 60000)) : null;
    };
    const statuses = lines.map((line, n) => "Line " + (n + 1) +
      " (" + text(line.label || "Server", 28) + "): " + text(line.stream_type || "auto", 16) +
      " • " + text(line.health_status || "unknown", 22) +
      " • checked " + (ageMin(line.last_checked_at) === null ? "never" : ageMin(line.last_checked_at) + "m ago"));
    return "📺 " + text(channel.name, 110) + (channel.is_active ? "" : " ⚪ INACTIVE") + "\nCategory: " + text(channel.category, 65) +
      "\nEPG: " + text(channel.epg_id || "Not linked", 80) +
      "\nChannel ID: " + channel.id + "\nActive lines: " +
      (totalLines === null ? lines.length + (lines.length === 20 ? " (first 20 shown)" : "")
                           : totalLines + (totalLines > lines.length ? " (first " + lines.length + " shown)" : "")) +
      (statuses.length ? "\n" + statuses.join("\n") : "") +
      "\n\nManage protected playback details in the authenticated NCA Admin:\n" + ADMIN_SITE;
  }

  // NCA private admin extensions: only allowlisted private chats reach these operations.
  const uuidValid = id => /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(id||"");
  async function writeDb(path, method, body, {ignoreDuplicates=false, expectRows=false}={}) {
    const res = await fetcher((env.SUPABASE_URL||"").replace(/\/+$/,"") + "/rest/v1/" + path, {
      method, headers: {
        apikey: env.SUPABASE_SERVICE_ROLE_KEY,
        Authorization: "Bearer " + env.SUPABASE_SERVICE_ROLE_KEY,
        "Content-Type":"application/json", Accept:"application/json",
        Prefer: (ignoreDuplicates?"resolution=ignore-duplicates,":"resolution=merge-duplicates,") +
          (expectRows?"return=representation":"return=minimal"),
      },
      ...(body === undefined ? {} : {body:JSON.stringify(body)}),
      signal: AbortSignal.timeout(10000),
    });
    if(!res.ok) { await res.body?.cancel().catch(() => {}); throw Error("Database update failed (HTTP " + res.status + ")"); }
    if(!expectRows) { await res.body?.cancel().catch(() => {}); return []; }
    const rawBody = new TextDecoder().decode(
      await readLimitedBytes(res, { limit: 1024 * 1024 }));
    return rawBody.trim() ? JSON.parse(rawBody) : [];
  }
  // T19: audit failure must not report failure for an applied mutation.
  async function audit(chatId, actor, action, target="") {
    try {
      await writeDb("nca_bot_audit","POST",{chat_id:chatId,actor_id:actor,action,target_id:String(target).slice(0,150)});
    } catch (_) {
      console.error(JSON.stringify({event:'telegram_audit_write_failed',action}));
    }
  }
  // Atomic RPCs (migration 20261221090000); null = unavailable, caller
  // falls back to the conditional legacy path (pre-migration deploy).
  // T3-13: null ONLY when the RPC is missing (pre-migration). Any other
  // failure (timeout after commit, DB error) throws so callers surface
  // try-later instead of falling into the racy legacy path.
  async function rpc(name, args) {
    const res = await fetcher((env.SUPABASE_URL||"").replace(/\/+$/,"") +
      "/rest/v1/rpc/" + name, {
        method: "POST",
        headers: { apikey: env.SUPABASE_SERVICE_ROLE_KEY,
          Authorization: "Bearer " + env.SUPABASE_SERVICE_ROLE_KEY,
          "Content-Type": "application/json" },
        body: JSON.stringify(args),
        signal: AbortSignal.timeout(10000),
      });
    if (!res.ok) {
      let code = null;
      try {
        const detail = await readLimitedJson(res, { limit: 16384, fallback: null });
        if (typeof detail?.code === 'string') code = detail.code;
      } catch (_) { /* status alone */ }
      if (res.status === 404 || code === 'PGRST202') return null;
      console.error(JSON.stringify({event:'telegram_rpc_failed', rpc:name, status:res.status}));
      throw new Error("Database update failed (RPC " + name + ")");
    }
    const rawBody = await readLimitedText(res, { limit: 262144 });
    return rawBody.trim() ? JSON.parse(rawBody) : null;
  }
  async function getPrefs(chatId){
    const rows=await database("nca_bot_preferences?select=chat_id,alert_enabled,monitor_enabled,football_enabled&chat_id=eq."+chatId+"&limit=1",env);
    return rows[0]||null;
  }
  async function setPrefs(chatId,changes,actor=null,action="prefs"){
    // T19: atomic merge + audit in one transaction when the RPC exists.
    const result = await rpc("set_bot_prefs", {
      p_chat_id: chatId, p_actor_id: actor, p_action: action,
      p_alert: changes.alert_enabled ?? null,
      p_monitor: changes.monitor_enabled ?? null,
      p_football: changes.football_enabled ?? null,
    });
    if (result && typeof result === "object") return result;
    const old=await getPrefs(chatId);
    await writeDb("nca_bot_preferences?on_conflict=chat_id","POST",{
      chat_id:chatId, alert_enabled:old?.alert_enabled??false,
      monitor_enabled:old?.monitor_enabled??false,
      football_enabled:old?.football_enabled??false, ...changes,
      updated_at:new Date().toISOString(),
    });
    await audit(chatId,actor,action);
    return getPrefs(chatId);
  }
  function prefsText(p){
    return "🔔 Private Admin Notifications\nSubscribed: "+(p?"Yes":"No")+
    "\nAlerts: "+(p?.alert_enabled?"ON":"OFF")+
    "\nStream monitoring: "+(p?.monitor_enabled?"ON":"OFF")+
    "\nFootball events: "+(p?.football_enabled?"ON":"OFF")+
    (p && !p.alert_enabled && (p.monitor_enabled || p.football_enabled)
      ? "\n⚠️ Alerts are OFF: monitoring and football notifications are paused." : "")+
    "\n\n/subscribe enables all; /unsubscribe disables all.\n" +
    "/alerts on|off  /monitor on|off  /football on|off\n" +
    "/digest on|off — Myanmar daily summary at 08:00 MMT (opt-in)";
  }
  function prefsKeyboard(p){
    const btn=(label,col,on)=>({text:(on?"✅ ":"⬜ ")+label,
      callback_data:"pref:"+col+":"+(on?"off":"on")});
    return {inline_keyboard:[
      [btn("Alerts","alerts",p?.alert_enabled),btn("Monitor","monitor",p?.monitor_enabled)],
      [btn("Football","football",p?.football_enabled),
       {text:"📋 Digest",callback_data:"/digest"}],
      [{text:"🏠 Menu",callback_data:"/start"}],
    ]};
  }
  async function allChannels(){
    return cachedTable('channels', () =>
      databaseAll("channels?select=id,name,category,is_active,epg_id,epg_source&order=name.asc,id.asc",env));
  }
  async function lineStatuses(){
    return cachedTable('lines', () =>
      databaseAll("channel_lines?select=id,channel_id,label,stream_type,health_status,last_checked_at,telegram_probe_status,telegram_probe_checked_at,is_active&order=id.asc",env));
  }
  // T6/T3-10: window before LIMIT, narrowed per caller so >300 fixtures
  // in a wide window cannot hide upcoming ones from readiness/pulse.
  async function fixtures(fromMs = -2*86400000, toMs = 8*86400000){
    const now=clock().getTime();
    const from=new Date(now+fromMs).toISOString();
    const to=new Date(now+toMs).toISOString();
    // T2-11: paginate (databaseAll) instead of a silent limit=300 that
    // dropped later-kickoff matches from alerts/readiness entirely.
    return databaseAll("matches?select=id,league,home_team,away_team,kickoff_at,is_live,is_finished,is_featured,home_score,away_score,status_short,is_active,publish_state&is_active=eq.true&publish_state=eq.published&deleted_at=is.null&kickoff_at=gte."+from+"&kickoff_at=lt."+to+"&order=kickoff_at.asc,id.asc",env,1000);
  }
  const truncatedNote = rows => rows?.truncated
    ? "\n⚠️ Fixture list truncated at 1000; later matches may be missing." : "";
  async function fixtureById(id){
    const rows=await database("matches?select=id,league,home_team,away_team,kickoff_at,is_live,is_finished,is_featured,home_score,away_score,status_short,is_active,publish_state&id=eq."+id+"&publish_state=eq.published&deleted_at=is.null&limit=1",env);
    return rows[0]||null;
  }
  async function mappings(){
    return cachedTable('mappings', async () => {
    const [links,manual,epg]=await Promise.all([
      databaseAll("stream_links?select=match_id,channel_id&is_active=eq.true&channel_id=not.is.null&order=id.asc",env),
      databaseAll("nca_bot_match_channels?select=match_id,channel_id&order=match_id.asc,channel_id.asc",env),
      databaseAll("nca_epg_auto_match_channels?select=match_id,channel_id,last_verified_at&order=match_id.asc,channel_id.asc",env)
    ]);
    // Auto TV guide assignments must have a recent schedule verification.
    const cutoff=clock().getTime()-36*3600000;
    const freshEpg=epg.filter(x=>Date.parse(x.last_verified_at)>=cutoff);
    const result=new Map();
    for(const link of links.concat(manual,freshEpg)){
      if(!uuidValid(link.match_id)||!uuidValid(link.channel_id))continue;
      if(!result.has(link.match_id)) result.set(link.match_id,new Set());
      result.get(link.match_id).add(link.channel_id);
    }
    return result;
    });
  }
  const displayMatch=m => text(m.home_team,44)+" vs "+text(m.away_team,44);
  const matchTime=m=>dateInMyanmar(m.kickoff_at);
  function channelNames(ids,channels){
    const map=new Map(channels.map(x=>[x.id,x.name]));
    return [...(ids||[])].map(id=>map.get(id)).filter(Boolean).slice(0,8);
  }
  async function matchDetail(matchId){
    if(!uuidValid(matchId))return "Invalid match ID.";
    const [m,channels,mapping]=await Promise.all([fixtureById(matchId),allChannels(),mappings()]);
    if(!m)return "Match not found in published fixtures.";
    const broadcastIds=[...(mapping.get(m.id)||[])];
    const broadcast=channelNames(broadcastIds,channels);
    const inactiveMapped=channels.filter(c=>broadcastIds.includes(c.id)&&!c.is_active).length;
    return "⚽ "+displayMatch(m)+"\nLeague: "+text(m.league,70)+
      "\nKickoff: "+matchTime(m)+"\nStatus: "+(m.is_live?"LIVE":m.is_finished?"Finished":"Scheduled")+
      "\nChannels (confirmed in NCA database):\n"+
      (broadcast.length?broadcast.map(n=>"📺 "+text(n,80)).join("\n"):"Not assigned / not verified")+
      (inactiveMapped?"\n⚪ "+inactiveMapped+" mapped channel(s) currently INACTIVE":"")+
      "\n\nMatch ID: "+m.id+"\nTo add an explicit mapping: /mapmatch MATCH_ID CHANNEL_ID";
  }
  async function matchReadiness(){
    const [ms, channelRows, assignments, lines] = await Promise.all([
      fixtures(-6*3600000, 24*3600000), allChannels(), mappings(), lineStatuses(),
    ]);
    const now=clock().getTime();
    const upcomingAll=ms.filter(m=>!m.is_finished &&
      Date.parse(m.kickoff_at)>=now-30*60000 &&
      Date.parse(m.kickoff_at)<=now+3*3600000)
      .sort((a,b)=>Number(b.is_featured===true)-Number(a.is_featured===true));
    const upcoming=upcomingAll.slice(0,12);
    if(!upcoming.length)return "⚽ No published matches in the next three hours.";
    // T27: single source = bot probe status + age; >30min is unknown.
    const probeAgeMin = l => {
      const at = Date.parse(l.telegram_probe_checked_at);
      return Number.isFinite(at) ? Math.max(0, Math.round((now-at)/60000)) : null;
    };
    const healthyLine = new Set(lines.filter(l=>l.is_active &&
      (l.telegram_probe_status==="healthy"||l.telegram_probe_status==="slow") &&
      probeAgeMin(l)!==null && probeAgeMin(l)<=30).map(l=>l.channel_id));
    const newestProbeAge = ids => {
      const ages=lines.filter(l=>l.is_active && ids.includes(l.channel_id))
        .map(probeAgeMin).filter(a=>a!==null);
      return ages.length ? Math.min(...ages) : null;
    };
    const activeChannels=new Set(channelRows.filter(c=>c.is_active).map(c=>c.id));
    return "⚽ UPCOMING MATCH READINESS (bot HTTP probe, ≤30m old counts)\n"+
      upcoming.map(m=>{
        const channels=[...(assignments.get(m.id)||[])].filter(id=>activeChannels.has(id));
        const ready=channels.filter(id=>healthyLine.has(id)).length;
        const condition=!channels.length?"⚠️ No mapped channel":
          ready===0?"🔴 No recently reachable mapped line":
          ready<channels.length?"🟡 Partial reachability":"🟢 Reachable mapping";
        const age=newestProbeAge(channels);
        return (m.is_featured?"⭐ Featured • ":"")+displayMatch(m)+"\n"+matchTime(m)+"\n"+
          condition+" • "+ready+"/"+channels.length+" mapped channel(s) bot-probe reachable"+
          " • probe checked "+(age===null?"never":age+"m ago");
      }).join("\n\n")+
      (upcomingAll.length>12?"\n⚠️ Showing 12 of "+upcomingAll.length+" matches in window.":"")+truncatedNote(ms)+"\n\nFirst-chunk reachability is not proof of video playback.";
  }
  function pagedMatches(sorted, page, prefix, render, heading, footer) {
    const pageSize=9, pages=Math.max(1,Math.ceil(sorted.length/pageSize));
    const current=Math.min(Math.max(Number(page)||0,0),pages-1);
    const slice=sorted.slice(current*pageSize,current*pageSize+pageSize);
    const nav=[];
    if(current>0)nav.push({text:"⬅️ Previous",callback_data:prefix+":"+(current-1)});
    if(current+1<pages)nav.push({text:"Next ➡️",callback_data:prefix+":"+(current+1)});
    const keyboard={inline_keyboard:[...(nav.length?[nav]:[]),
      [{text:"🏠 Menu",callback_data:"/start"}]]};
    return {responseText:heading+" ("+sorted.length+") • page "+(current+1)+"/"+pages+"\n"+
      slice.map(render).join("\n\n")+footer, keyboard};
  }
  const upcomingFirst = (a,b,now) => {
    const rank=m=>m.is_live?0:!m.is_finished&&Date.parse(m.kickoff_at)>=now-2*3600000?1:2;
    return rank(a)-rank(b) || (rank(a)===2
      ? Date.parse(b.kickoff_at)-Date.parse(a.kickoff_at)
      : Date.parse(a.kickoff_at)-Date.parse(b.kickoff_at));
  };
  async function broadcastList(page=0){
    const [matches,channels,mapping]=await Promise.all([fixtures(),allChannels(),mappings()]);
    const now=clock().getTime();
    const relevant=matches.filter(m=>(new Date(m.kickoff_at).getTime()>=now-2*86400000)&&
      (new Date(m.kickoff_at).getTime()<=now+7*86400000))
      .sort((a,b)=>upcomingFirst(a,b,now));
    if(!relevant.length)return {responseText:"No published fixtures in the recent/upcoming window."};
    return pagedMatches(relevant,page,"bc",m=>{
      const names=channelNames(mapping.get(m.id),channels);
      return "• "+displayMatch(m)+(m.is_live?" 🔴 LIVE":m.is_finished?" (finished)":"")+"\n"+matchTime(m)+
        "\n📺 "+(names.length?names.map(n=>text(n,55)).join(", "):"Channel not assigned");
    },"⚽ NCA MATCH CHANNEL SCHEDULE (live/upcoming first)",
      "\n\nUse /match MATCH_ID for details. No broadcast rights or live playback guarantees are inferred."+truncatedNote(matches));
  }
  async function matchList(page=0){
    const ms=await fixtures(),now=clock().getTime();
    const relevant=ms.filter(m=>{const d=new Date(m.kickoff_at).getTime();return d>=now-2*86400000 && d<=now+7*86400000;})
      .sort((a,b)=>upcomingFirst(a,b,now));
    if(!relevant.length)return {responseText:"No upcoming published football fixtures in the next 7 days."};
    return pagedMatches(relevant,page,"mt",m=>
      "• "+displayMatch(m)+(m.is_finished?" (finished "+String(m.home_score??"-")+"-"+String(m.away_score??"-")+")":"")+
      "\n"+text(m.league,55)+" • "+matchTime(m)+(m.is_live?" 🔴 LIVE":"")+"\nID: "+m.id,
      "⚽ Published Fixtures (live/upcoming first, finished last)",
      "\n\nUse /broadcasts for mapped TV channels."+truncatedNote(ms));
  }
  async function stats(){
    const [channels,lines,ms]=await Promise.all([allChannels(),lineStatuses(),fixtures()]);
    const count=v=>lines.filter(l=>l.is_active&&l.health_status===v).length;
    return "📊 NCA DATABASE STATS\nChannels: "+channels.length+
      "\nActive: "+channels.filter(x=>x.is_active).length+
      "\nInactive: "+channels.filter(x=>!x.is_active).length+
      "\nChannel Lines (all): "+lines.length+"\nActive lines: "+lines.filter(l=>l.is_active).length+
      "\nHealthy: "+count("healthy")+"\nSlow: "+count("slow")+
      "\nFailed: "+count("failed")+"\nUnknown: "+count("unknown")+
      "\nPublished matches (last 2d–next 8d): "+ms.length+(ms.truncated?" (truncated at 300)":"")+
      (channels.truncated||lines.truncated?"\n⚠️ Catalog counts truncated at 5,000 rows.":"")+
      "\n\nReachability is not proof of playable video.";
  }
  async function logReport(chatId){
    const [events,lines,channels]=await Promise.all([
      database("nca_bot_audit?select=action,target_id,created_at&chat_id=eq."+chatId+"&order=created_at.desc&limit=12",env),
      lineStatuses(), allChannels()
    ]);
    const channelName=new Map(channels.map(c=>[c.id,c.name]));
    const allFailed=lines.filter(x=>x.is_active&&x.health_status==="failed");
    const failed=allFailed.slice(0,8);
    return "🧾 Private Admin Audit (latest "+events.length+")\n"+
      (events.length?events.map(e=>"• "+text(e.action,35)+" "+text(e.target_id,32)+"\n"+dateInMyanmar(e.created_at)).join("\n"):"No recorded actions.")+
      "\n\nFailed channel lines: "+allFailed.length+(allFailed.length>8?" (first 8 shown)":"")+(failed.length?"\n"+failed.map(x=>text(channelName.get(x.channel_id)||x.channel_id,60)).join("\n"):"")+
      "\n\nThis is an audit/health summary, not raw Supabase runtime logs.";
  }
  async function backupReport(){
    // T2-31: verify the actual source-backup manifest metadata.
    let manifestNote="Source backup manifest: could not verify (fetch failed).";
    try {
      const res=await fetcher(
        "https://raw.githubusercontent.com/nyeinchanaung75299-eng/football-stream-app/feed/public/project-backup/source-latest.json",
        {redirect:"error",signal:AbortSignal.timeout(10000)});
      if (res.ok) {
        const m=await readLimitedJson(res,{limit:8192,fallback:null});
        const at=Date.parse(m?.generated_at||"");
        const ageDays=Number.isFinite(at)?Math.max(0,Math.floor((clock().getTime()-at)/86400000)):null;
        manifestNote="Source backup manifest: commit "+text(m?.source_commit,12)+
          ", size "+Number(m?.size_bytes||0)+" bytes"+
          (ageDays===null?", generated_at unknown":", "+ageDays+" day(s) old"+
            (ageDays>7?" ⚠️ STALE":""))+".";
      }
    } catch (_) { /* note above */ }
    return "🗃️ Backup report\n"+manifestNote+"\n"+await stats()+
      "\n\nNo actual backup has been created by this command. " +
      "Check managed backups and restore points in the secured Supabase Dashboard.";
  }
  function managePage(rows,page){
    const n=Math.max(1,Math.ceil(rows.length/8));
    const cur=Math.min(n-1,Math.max(0,Number(page)||0));
    const inline_keyboard=rows.slice(cur*8,cur*8+8).map(row=>[{
      text:(row.is_active?"🟢 ":"⚪ ")+text(row.name,45),
      callback_data:"toggle:"+row.id,
    }]);
    const nav=[];
    if(cur>0)nav.push({text:"⬅️",callback_data:"manage:"+(cur-1)});
    if(cur<n-1)nav.push({text:"➡️",callback_data:"manage:"+(cur+1)});
    if(nav.length)inline_keyboard.push(nav);
    inline_keyboard.push([{text:"🏠 Menu",callback_data:"/start"}]);
    return {responseText:"🛠️ Channel Management ("+rows.length+") • "+(cur+1)+"/"+n+
      "\nSelect a channel to confirm Enable/Disable.",keyboard:{inline_keyboard}};
  }
  async function handleToggle(raw,chatId,actor){
    const parts=raw.split(":"),id=parts[1];
    if(!uuidValid(id))return {responseText:"Invalid Channel ID."};
    const channels=await allChannels(),c=channels.find(x=>x.id===id);
    if(!c)return {responseText:"Channel not found."};
    if(parts[0]==="toggle")return {
      responseText:"⚠️ Confirm Channel status change\n"+text(c.name,80)+
      "\nCurrent: "+(c.is_active?"Active":"Inactive")+
      "\nRequested: "+(c.is_active?"Disable":"Enable")+
      "\n(This confirmation expires in 5 minutes.)",
      keyboard:{inline_keyboard:[[
        {text:c.is_active?"Disable Channel":"Enable Channel",
         callback_data:"manage"+(c.is_active?"off":"on")+":"+id+":"+
           Math.floor(clock().getTime()/60000+5)},
        {text:"Cancel",callback_data:"/manage"},
      ]]},
    };
    // T19: confirmations expire; old buttons cannot flip a channel later.
    const expiryMin=Number(parts[2]);
    if(!Number.isSafeInteger(expiryMin) || expiryMin < clock().getTime()/60000)
      return {responseText:"This confirmation has expired. Open /manage again."};
    if(parts[0]==="manageon" && c.is_active)return {responseText:"Channel already active."};
    if(parts[0]==="manageoff" && !c.is_active)return {responseText:"Channel already inactive."};
    const newState=parts[0]==="manageon";
    const outcome=await rpc("toggle_channel_bot",{
      p_chat_id:chatId,p_actor_id:actor,p_channel_id:id,
      p_expected:!newState,p_new:newState});
    if(outcome==="already")
      return {responseText:"Channel already "+(newState?"active":"inactive")+"."};
    if(outcome==="not_found")
      return {responseText:"Channel not found."};
    if(outcome!=="ok"){
      // Conditional PATCH: only flips from the expected state (T19).
      const changed=await writeDb(
        "channels?id=eq."+id+"&is_active=eq."+String(!newState),"PATCH",
        {is_active:newState,updated_at:new Date().toISOString()},
        {expectRows:true});
      if(!Array.isArray(changed)||!changed.length)
        return {responseText:"Channel already "+(newState?"active":"inactive")+"."};
      await audit(chatId,actor,newState?"channel_enable":"channel_disable",id);
    }
    invalidateTables('channels','lines');
    return {responseText:"✅ "+text(c.name,85)+" is now "+(newState?"Active":"Inactive")+
      ".\nThis changes NCA channel availability. Use /manage to change it back."};
  }
  async function mapAction(raw,chatId,actor){
    const p=raw.trim().split(/\s+/),cmd=p[0].split("@")[0].toLowerCase(); // T2-1
    const confirming=cmd==="/confirmmap"||cmd==="/confirmunmap";
    if(confirming){
      // T3-12: confirmation requires a server-issued one-time nonce.
      const nonce=p[1];
      if(p.length!==2||!/^[A-Za-z0-9_-]{8,64}$/.test(nonce||""))
        return {responseText:"Usage: "+cmd+" NONCE (from the /mapmatch prompt)"};
      return confirmMapNonce(nonce, cmd==="/confirmmap", chatId, actor);
    }
    if(p.length!==3||!uuidValid(p[1])||!uuidValid(p[2]))
      return {responseText:"Usage: "+cmd+" MATCH_UUID CHANNEL_UUID"};
    const matchId=p[1],channelId=p[2];
    const [match,channels]=await Promise.all([fixtureById(matchId),allChannels()]);
    const channel=channels.find(x=>x.id===channelId);
    if(!match||!channel)return {responseText:"Match or channel not found."};
    const add=cmd==="/mapmatch";
    // T-27: unmap always allowed (stale mapping cleanup).
    if(add&&!channel.is_active)return {responseText:"Channel is inactive; enable it in /manage first."};
    if(add&&match.is_finished)return {responseText:"Match is already finished."};
    const nonce=crypto.randomUUID().replace(/-/g,"").slice(0,24);
    try {
      await writeDb("nca_bot_pending_actions?on_conflict=nonce","POST",{
        nonce,chat_id:chatId,action:add?"map":"unmap",
        match_id:matchId,channel_id:channelId,
        expires_at:new Date(clock().getTime()+5*60000).toISOString(),
      });
    } catch (_) {
      return {responseText:"Confirmation store unavailable. Try again later."};
    }
    return {responseText:"Confirm "+(add?"adding":"removing")+" broadcast mapping:\n"+
      displayMatch(match)+"\n📺 "+text(channel.name,70)+
      "\nExpires in 5 minutes. Tap Confirm, or send /confirm"+(add?"map ":"unmap ")+nonce,
      keyboard:{inline_keyboard:[[
        {text:"✅ Confirm",callback_data:"mapok:"+nonce},
        {text:"Cancel",callback_data:"/broadcasts"},
      ]]}};
  }
  async function confirmMapNonce(nonce, expectAdd, chatId, actor){
    const rows=await database("nca_bot_pending_actions?select=nonce,chat_id,action,match_id,channel_id,expires_at&nonce=eq."+
      encodeURIComponent(nonce)+"&limit=1",env).catch(()=>[]);
    const pending=rows[0];
    if(!pending||String(pending.chat_id)!==String(chatId)||
        Date.parse(pending.expires_at)<=clock().getTime())
      return {responseText:"This confirmation has expired. Send /mapmatch again."};
    const add=pending.action==="map";
    if(expectAdd!==null && expectAdd!==add)
      return {responseText:"Confirmation does not match this action. Send /mapmatch again."};
    // T-27: atomic claim -- conditional DELETE ... RETURNING; a
    // double-tap second caller gets 0 rows and stops.
    let claimed;
    try {
      claimed=await writeDb("nca_bot_pending_actions?nonce=eq."+
        encodeURIComponent(nonce)+"&chat_id=eq."+chatId,"DELETE",undefined,
        {expectRows:true});
    } catch (_) {
      return {responseText:"Confirmation store unavailable. Try again later."};
    }
    if(!Array.isArray(claimed)||!claimed.length)
      return {responseText:"This confirmation was already used. Send /mapmatch again."};
    const matchId=pending.match_id,channelId=pending.channel_id;
    const [match,channels]=await Promise.all([fixtureById(matchId),allChannels()]);
    const channel=channels.find(x=>x.id===channelId);
    if(!match||!channel)return {responseText:"Match or channel not found."};
    const outcome=await rpc("map_match_channel_bot",{
      p_chat_id:chatId,p_actor_id:actor,p_match_id:matchId,
      p_channel_id:channelId,p_add:add});
    let result=outcome;
    if(outcome===null){
      // Legacy fallback (RPC missing only): detect no-op explicitly.
      const existing=await database("nca_bot_match_channels?select=match_id&match_id=eq."+
        matchId+"&channel_id=eq."+channelId+"&limit=1",env);
      if(add&&existing.length)result="already";
      else if(!add&&!existing.length)result="not_mapped";
      else{
        if(add) await writeDb("nca_bot_match_channels?on_conflict=match_id,channel_id","POST",{
          match_id:matchId,channel_id:channelId,source:"admin_manual",
        });
        else await writeDb("nca_bot_match_channels?match_id=eq."+matchId+"&channel_id=eq."+channelId,"DELETE");
        await audit(chatId,actor,add?"mapmatch":"unmapmatch",matchId+":"+channelId);
        result="ok";
      }
    }
    if(result==="already")
      return {responseText:"ℹ️ Already mapped.\n"+displayMatch(match)+" → "+text(channel.name,70)};
    if(result==="not_mapped")
      return {responseText:"ℹ️ That manual mapping did not exist; nothing removed."};
    invalidateTables('mappings');
    return {responseText:add
      ? "✅ Channel–match mapping saved.\n"+displayMatch(match)+" → "+text(channel.name,70)
      : "✅ Manual mapping removed (existing stream-link mappings remain unchanged)."};
  }
  async function filterChannels(query,page){
    const raw=query.trim().toLowerCase();
    const allowed=["dash","hls","mp4","flv","auto","healthy","slow","failed","unknown","active","inactive"];
    if(!allowed.includes(raw))return {
      responseText:"🔎 Filter by stream type, status or availability.\n"+
      "Usage: /filter dash\nOptions: "+allowed.join(", "),
    };
    const [channels,lines]=await Promise.all([allChannels(),lineStatuses()]);
    const ids=new Set(lines.filter(l=>l.is_active&&
      (l.stream_type===raw||l.health_status===raw)).map(l=>l.channel_id));
    const rows=channels.filter(c=>raw==="active"?c.is_active:
      raw==="inactive"?!c.is_active:ids.has(c.id));
    return makePage(rows,page,"filter:"+raw,"Filter: "+raw);
  }
  // #98 admin daily digest (Myanmar). Quota note: Vercel/Cloudflare KV
  // usage is not readable from this bot (no such API keys in its env
  // allowlist), so the digest reports DB-side load proxies instead and
  // says so, rather than inventing quota numbers.
  async function digestSubscribed(chatId){
    try {
      const rows=await database("nca_bot_digest_subs?select=chat_id&chat_id=eq."+
        chatId+"&limit=1",env);
      return rows.length>0;
    } catch (_) { return false; } // pre-migration table absent
  }
  async function dailyDigest(){
    const today=myanmarDay(clock());
    const [ms,channelRows,lines]=await Promise.all([
      fixtures(-18*3600000,30*3600000),allChannels(),lineStatuses()]);
    const todayMatches=ms.filter(m=>
      myanmarDay(new Date(m.kickoff_at))===today);
    const live=todayMatches.filter(m=>m.is_live===true);
    const finished=todayMatches.filter(m=>m.is_finished===true);
    const featured=todayMatches.filter(m=>m.is_featured===true);
    const upcoming=todayMatches.filter(m=>!m.is_finished &&
      Date.parse(m.kickoff_at)>=clock().getTime())
      .sort((a,b)=>Date.parse(a.kickoff_at)-Date.parse(b.kickoff_at))
      .slice(0,5);
    const activeLines=lines.filter(l=>l.is_active);
    const probeFailed=activeLines.filter(l=>
      l.telegram_probe_status==="failed");
    const healthFailed=activeLines.filter(l=>l.health_status==="failed");
    const names=new Map(channelRows.map(c=>[c.id,c.name]));
    const brokenByChannel=new Map();
    for(const l of probeFailed)
      brokenByChannel.set(l.channel_id,
        (brokenByChannel.get(l.channel_id)||0)+1);
    const brokenTop=[...brokenByChannel.entries()]
      .sort((a,b)=>b[1]-a[1]).slice(0,5)
      .map(([id,n])=>"• "+text(names.get(id)||"Channel",60)+
        " — probe failed line "+n+" ခု");
    const dayAgo=new Date(clock().getTime()-86400000).toISOString();
    const countOrNull=path=>databaseCount(path).catch(()=>null);
    const [reports24,pendingReminders,deliveryFailed24]=await Promise.all([
      countOrNull("nca_viewer_reports?select=id&created_at=gte."+dayAgo+"&limit=1"),
      countOrNull("nca_viewer_reminders?select=chat_id&delivered_at=is.null&limit=1"),
      countOrNull("nca_bot_delivery_attempts?select=id&outcome=eq.failed&created_at=gte."+dayAgo+"&limit=1"),
    ]);
    const num=v=>v===null?"—":String(v);
    return "📋 NCA နေ့စဉ် အကျဉ်းချုပ် ("+today+")\n"+
      "⚽ ယနေ့ပွဲ: "+todayMatches.length+" ပွဲ (featured "+featured.length+
      "၊ live "+live.length+"၊ ပြီးဆုံး "+finished.length+")\n"+
      (upcoming.length?"နောက်လာမည့်ပွဲများ:\n"+upcoming.map(m=>
        "• "+displayMatch(m)+" — "+matchTime(m)).join("\n")+"\n"
        :"ယနေ့ နောက်ပွဲ မရှိတော့ပါ။\n")+
      "📺 Channel: active "+channelRows.filter(c=>c.is_active).length+
      " / line "+activeLines.length+" ခု\n"+
      "🔴 ပျက်နေသော line: server probe failed "+probeFailed.length+
      " ခု၊ health failed "+healthFailed.length+" ခု\n"+
      (brokenTop.length?"အပျက်ဆုံး channel များ:\n"+brokenTop.join("\n")+"\n":"")+
      "🚩 Viewer report (24h): "+num(reports24)+
      " • ပို့ရန်ကျန် reminder: "+num(pendingReminders)+
      " • alert ပို့မရတာ (24h): "+num(deliveryFailed24)+"\n"+
      (ms.truncated?"⚠️ ပွဲစာရင်း ၃၀၀ တွင် ဖြတ်ထားသဖြင့် နောက်ပွဲအချို့ မပါနိုင်ပါ။\n":"")+
      "📊 Quota: Vercel/KV usage ကို bot က မမြင်ရပါ (API key မရှိပါ) — "+
      "အထက်က ကိန်းများသည် load အနီးစပ်ဆုံး ဖြစ်သည်။ "+
      "အတိအကျကို Vercel/Cloudflare dashboard တွင် စစ်ပါ။";
  }
  // T11: format check + throttle before the DB lookup, shared digest compare.
  async function pulseAuthorized(req){
    const key=req.headers.get("x-nca-pulse-key")||"";
    if(!/^[0-9a-f]{64}$/i.test(key))return false;
    if(!secretAttemptAllowed('admin-pulse',req))return false;
    let rows;
    try {
      rows=await database("nca_bot_scheduler?select=secret_sha256,prev_secret_sha256,prev_expires_at&id=eq.1&limit=1",env);
    } catch (_) {
      try { rows=await database("nca_bot_scheduler?select=secret_sha256&id=eq.1&limit=1",env); }
      catch (_) { return false; }
    }
    const prevOk=rows[0]?.prev_secret_sha256 &&
      (!rows[0].prev_expires_at || Date.parse(rows[0].prev_expires_at)>Date.now()) &&
      await sameSecretDigest(key, rows[0].prev_secret_sha256);
    const ok=prevOk || await sameSecretDigest(key, rows[0]?.secret_sha256||"");
    if(!ok)noteSecretFailure('admin-pulse',req);
    return ok;
  }
  let pulseRunning=false; // in-isolate overlap guard (T16)
  const scoreSeen=new Map(); // match id -> total goals (T3-34 debounce)
  const menuCleanupSent=new Set(); // T3-32: cleanup message once per chat
  async function pulse(){
    // T16: no overlapping pulses (DB lease + in-isolate guard) and a 45s
    // budget so a pulse cannot run into the next 2-minute tick.
    if(pulseRunning)return {ok:true,skipped:'overlap'};
    pulseRunning=true;
    try {
      return await pulseOnce();
    } finally {
      pulseRunning=false;
      // T-36: release lease early (best effort; expiry is fallback).
      await rpc("release_bot_lease",{p_name:"admin-pulse"}).catch(()=>{});
    }
  }
  async function pulseOnce(){
    const deadline=Date.now()+45000;
    let lease;
    try { lease=await rpc("acquire_bot_lease",{p_name:"admin-pulse",p_seconds:110}); }
    catch (_) { return {ok:false,skipped:'lease_error'}; }
    if(lease===false)return {ok:true,skipped:'lease'};
    let stored=[];
    try {
      stored=await databaseAll("nca_bot_preferences?select=chat_id,alert_enabled,monitor_enabled,football_enabled&alert_enabled=eq.true&order=chat_id.asc",env);
    } catch (_) {
      console.error(JSON.stringify({event:'telegram_pulse_prefs_failed'}));
    }
    const allowlist=new Set(parseAdminIds(env.TG_ADMIN_USER_IDS).ids);
    const prefs=stored.filter(x=>allowlist.has(String(x.chat_id)));
    // Continue checking channel health when no one can receive a notification.
    // Never bypass the private-admin allowlist just to make subscriber count nonzero.
    const skippedSubscribers=stored.length-prefs.length;
    const recordDelivery=async(chatId,kind,key,outcome,errorCode=null)=>{
      // Audit must never alter successful delivery or suppress a retry.
      // Only sanitized outcome codes are stored; never raw error text.
      try {
        await writeDb("nca_bot_delivery_attempts","POST",{
          chat_id:chatId,kind,event_key:key.slice(0,240),outcome,
          error_code:errorCode,
        });
      } catch (_) {
        console.warn("NCA Telegram delivery outcome could not be audited");
      }
    };
    const notify=async(chatId,kind,key,message)=>{
      const existing=await database("nca_bot_alert_state?select=event_key&chat_id=eq."+chatId+
        "&event_key=eq."+encodeURIComponent(key)+"&limit=1",env);
      if(existing.length)return;
      const result=await writeDb("nca_bot_alert_state?on_conflict=chat_id,event_key","POST",
        {chat_id:chatId,event_key:key},{ignoreDuplicates:true,expectRows:true});
      if(!result.length)return;
      try {
        await telegram("sendMessage",env.TG_ADMIN_BOT_TOKEN,{chat_id:chatId,
          text:truncateGraphemes(message,3500),disable_web_page_preview:true});
        await recordDelivery(chatId,kind,key,"sent");
      } catch (error) {
        const safeCode = typeof error?.code === "string" &&
          /^telegram_(http_[45][0-9]{2}|rejected)$/.test(error.code)
          ? error.code : "telegram_send_failed";
        await recordDelivery(chatId,kind,key,"failed",safeCode);
        // NEW-T1: only a definitive "not delivered, retry later"
        // (Telegram 429) releases the dedupe claim. Ambiguous failures
        // (timeout/network/5xx: Telegram may have delivered) and
        // non-retryable rejections (403 blocked, 400) KEEP the claim,
        // so a retry can never send the same alert twice. Trade-off:
        // an ambiguous failure that truly did not deliver loses that
        // one alert instead of duplicating it.
        if (safeCode === "telegram_http_429") {
          try {
            await writeDb("nca_bot_alert_state?chat_id=eq."+chatId+
              "&event_key=eq."+encodeURIComponent(key),"DELETE");
          } catch (_) { /* claim kept: still no duplicate */ }
          throw error;
        }
        console.error(JSON.stringify({
          event:'telegram_alert_claim_kept',kind,code:safeCode}));
        return;
      }
    };
    // Check a bounded, rotating subset; never return or send source URLs / DRM fields.
    let checked=0, probeErrors=0, probePatchErrors=0;
    let probeAttempted=0, probeRotationTarget=null, totalLineCount=null;
    try { // T-3: probe section isolated from football/digest.
      // NEW-T3: the old 40/pulse cap rotated at most 600 lines per
      // 30 minutes (15 pulses). Fetch up to 160 oldest-first candidates
      // and process waves of 12 until a 30s probe budget (reserving
      // the rest of the 45s pulse for football/digest alerts), so
      // fast lines rotate quickly and slow lines cannot pin the batch:
      // unprocessed candidates stay oldest and lead the next pulse.
      const totalLines=await databaseCount(
        "channel_lines?select=id&is_active=eq.true&limit=1").catch(()=>null);
      totalLineCount=totalLines;
      probeRotationTarget=totalLines===null?40
        :Math.max(12,Math.ceil(totalLines/15));
      const batchSize=Math.min(160,Math.max(40,probeRotationTarget*2));
      let lines;
      try {
        lines=await database(
          "channel_lines?select=id,channel_id,stream_url,referer,origin,"+
          "telegram_probe_status,telegram_probe_http_status,"+
          "telegram_probe_failure_streak,telegram_probe_checked_at,"+
          "telegram_probe_streak_started_at,"+
          "playback_status,last_playback_checked_at"+
          "&is_active=eq.true&order=telegram_probe_checked_at.asc.nullsfirst&limit="+batchSize,env);
      } catch (_) {
        lines=await database(
          "channel_lines?select=id,channel_id,stream_url,referer,origin,"+
          "telegram_probe_status,telegram_probe_http_status,"+
          "telegram_probe_failure_streak,telegram_probe_checked_at,"+
          "playback_status,last_playback_checked_at"+
          "&is_active=eq.true&order=telegram_probe_checked_at.asc.nullsfirst&limit="+batchSize,env);
      }
      // T16: fetch only this batch's channels, not the whole catalog.
      const batchIds=[...new Set(lines.map(l=>l.channel_id).filter(id=>/^[A-Za-z0-9-]{1,64}$/.test(id||'')))];
      // Chunked: 160 UUIDs in one in.() URL would approach header limits.
      const channelRows=(await Promise.all(
        Array.from({length:Math.ceil(batchIds.length/40)},(_,i)=>
          database("channels?select=id,name,is_active&id=in.("+
            batchIds.slice(i*40,i*40+40).join(",")+")",env)))).flat();
      const names=new Map(channelRows.filter(c=>c.is_active).map(c=>[c.id,c.name]));
      // Bound concurrency: adaptive waves, never streaming the media.
      // Independent of device playback and manifest/segment diagnostics.
      const probeDeadline=Math.min(deadline-10000,Date.now()+30000);
      // Wave width scales with the rotation target: at 12/wave a
      // 2400-line catalog (target 160/pulse) of slow 4.5s-timeout lines
      // only reached ~84 lines in the 30s budget and rotation slipped
      // past 30 minutes. 24/wave covers the full 160 batch even when
      // every line times out (7 waves x 4.5s), while small catalogs
      // keep the gentler 12-wide waves.
      const waveSize=Math.min(24,Math.max(12,
        Math.ceil(probeRotationTarget/3)));
      for(let offset=0;offset<lines.length;offset+=waveSize){
        if(Date.now()>probeDeadline)break;
        probeAttempted+=Math.min(waveSize,lines.length-offset);
        await Promise.allSettled(lines.slice(offset,offset+waveSize).map(async line=>{
          if(!names.has(line.channel_id)){
            // T5: stamp skipped lines so inactive/unlisted channels cannot
            // pin the rotation batch forever.
            await writeDb("channel_lines?id=eq."+line.id,"PATCH",{
              telegram_probe_status:"unknown",
              telegram_probe_checked_at:new Date().toISOString(),
            }).catch(()=>{});
            return;
          }
          try{
            const probe=await probeStreamFirstChunk(line.stream_url,{headers:{
              "Range":"bytes=0-4095","Accept":"*/*",
              ...(line.referer?{"Referer":line.referer}:{}),
              ...(line.origin?{"Origin":line.origin}:{}),
            },timeoutMs:4500});
            checked++;
            // A missing HTTP response (timeout/network error) is inconclusive:
            // it cannot prove that the Viewer cannot play the stream.
            const reachability=probe.status==="failed" && !probe.httpStatus
              ? "unknown" : probe.status;
            const previousFailures=Math.min(3,Math.max(0,
              Number(line.telegram_probe_failure_streak)||0));
            const failureStreak=reachability==="failed"
              ? Math.min(3,previousFailures+1) : 0;
            const checkedAt=new Date().toISOString();
            // Alert only after two consecutive HTTP probe failures,
            // not on a single failed request to a region-specific CDN.
            const failedNow=reachability==="failed" && previousFailures===1;
            const restored=previousFailures>=2 &&
              (reachability==="healthy"||reachability==="slow");
            let alertDelivered=true;
            if(failedNow || restored){
              // T-4: stable transition identity (not checked_at, which
              // changes each pulse and duplicates partial-429 alerts).
              const key="reachability:"+line.id+":"+
                (failedNow?"failed":"recovered")+":"+
                String(line.telegram_probe_streak_started_at ||
                  line.telegram_probe_checked_at || "first");
              if(!prefs.some(x=>x.monitor_enabled)) alertDelivered=false; // T2-6 hold transition
              const results=await Promise.allSettled(
                prefs.filter(x=>x.monitor_enabled).map(admin =>
                  notify(admin.chat_id,"health",key,
                    (failedNow?"⚠️ NCA SERVER HTTP PROBE FAILED TWICE (line ပျက်နေနိုင်ပါသည်)":"✅ NCA SERVER HTTP PROBE RECOVERED (line ပြန်ကောင်းပါပြီ)")+
                    "\n📺 "+text(names.get(line.channel_id),85)+
                    "\nServer HTTP: "+reachability+" (first chunk only)"+
                    "\nVideo: "+
                      (line.playback_status==="verified"
                        ? "previously verified on device" : "NOT VERIFIED by bot")+
                    "\nLast check: "+checkedAt+
                    "\nThe Viewer may still play on another network/VPN.")));
              alertDelivered=results.every(r=>r.status==="fulfilled");
            }
            // T3-4: only advance the streak once the transition alert
            // was delivered; otherwise keep the old streak so the next
            // pulse re-detects the transition and retries the alert.
            // Never overwrite health_status etc.
            try {
              const patch={
                telegram_probe_status:reachability,
                telegram_probe_http_status:probe.httpStatus,
                telegram_probe_latency_ms:probe.latencyMs,
                telegram_probe_failure_streak:alertDelivered
                  ? failureStreak : previousFailures,
                telegram_probe_checked_at:checkedAt,
              };
              // Streak start identity: set on 0->1, cleared on recovery.
              if (alertDelivered && failureStreak===1 && previousFailures===0)
                patch.telegram_probe_streak_started_at=checkedAt;
              if (alertDelivered && failureStreak===0)
                patch.telegram_probe_streak_started_at=null;
              try {
                await writeDb("channel_lines?id=eq."+line.id,"PATCH",patch);
              } catch (patchError) {
                if (!("telegram_probe_streak_started_at" in patch)) throw patchError;
                delete patch.telegram_probe_streak_started_at;
                await writeDb("channel_lines?id=eq."+line.id,"PATCH",patch);
              }
            } catch (_) {
              // T3-5: stamp checked_at alone so this line cannot pin
              // the rotation batch; count + log repeated failures.
              probePatchErrors++;
              console.error(JSON.stringify({
                event:'telegram_probe_patch_failed', line_id:line.id}));
              await writeDb("channel_lines?id=eq."+line.id,"PATCH",{
                telegram_probe_checked_at:checkedAt,
              }).catch(()=>{});
            }
          }catch{
            // Do not leak stream URLs or request headers to logs.
            probeErrors++;
          }
        }));
      }
    } catch (_) {
      console.error(JSON.stringify({event:'telegram_pulse_probe_failed'}));
    }
    try {
    if(prefs.some(p=>p.football_enabled) && Date.now()<deadline){
      const ms=(await fixtures(-6*3600000, 2*3600000)).filter(m=>{
        const t=new Date(m.kickoff_at).getTime(),now=clock().getTime();
        return t>=now-6*3600000 && t<=now+60*60000;
      });
      // Once per featured match, check mapped channels 15-45 min before kickoff.
      // Only private, allowlisted Admin subscribers may receive these reports.
      const featuredSoon=ms.filter(m=>m.is_featured===true && !m.is_finished &&
        Date.parse(m.kickoff_at)-clock().getTime()>=15*60000 &&
        Date.parse(m.kickoff_at)-clock().getTime()<=45*60000)
        .sort((a,b)=>Date.parse(a.kickoff_at)-Date.parse(b.kickoff_at)); // T2-11 no slice: deadline-bounded, claim-deduped
      if(featuredSoon.length){
        const [assignments,channelRows,lines]=await Promise.all([
          mappings(),allChannels(),lineStatuses(),
        ]);
        const active=new Set(channelRows.filter(c=>c.is_active).map(c=>c.id));
        // T27: same bot-probe source as /readiness.
        const recentlyReachable=new Set(lines.filter(l=>l.is_active &&
          (l.telegram_probe_status==="healthy" || l.telegram_probe_status==="slow") &&
          Date.parse(l.telegram_probe_checked_at)>=clock().getTime()-30*60000)
          .map(l=>l.channel_id));
        for(const match of featuredSoon){
          if(Date.now()>deadline)break;
          const mapped=[...(assignments.get(match.id)||[])].filter(id=>active.has(id));
          const reachable=mapped.filter(id=>recentlyReachable.has(id)).length;
          const state=!mapped.length?"⚠️ No channel assignment":
            !reachable?"🔴 No recent reachable mapped channel":
            reachable<mapped.length?"🟡 Some mapped channels reachable":
            "🟢 Mapped channels recently reachable";
          const alertKey="readiness:"+match.id+":"+String(match.kickoff_at);
          const alertMessage="⭐ NCA FEATURED MATCH READINESS\n"+displayMatch(match)+"\n"+
            matchTime(match)+"\n"+state+" ("+reachable+"/"+mapped.length+")"+
            "\nCheck /readiness or /broadcasts. First-chunk reachability only; playback unverified.";
          await Promise.allSettled(prefs.filter(x=>x.football_enabled)
            .map(p=>notify(p.chat_id,"readiness",alertKey,alertMessage)));
        }
      }
      // T3-34: kickoff and live handled separately so old live matches
      // cannot slice away an imminent kickoff; missed kickoffs (pulse
      // downtime) still alert once as "started Xm ago"; score alerts
      // only on goal/final, debounced by the alert-state key.
      const nowMs=clock().getTime();
      const kickoffSoon=ms.filter(m=>!m.is_finished &&
        Date.parse(m.kickoff_at)>=nowMs-30*60000 &&
        Date.parse(m.kickoff_at)<=nowMs+15*60000)
        .sort((a,b)=>Number(b.is_featured===true)-Number(a.is_featured===true)||
          Date.parse(a.kickoff_at)-Date.parse(b.kickoff_at)); // T2-11
      for(const m of kickoffSoon){
        if(Date.now()>deadline)break;
        const startedAgo=Math.round((nowMs-Date.parse(m.kickoff_at))/60000);
        await Promise.allSettled(prefs.filter(x=>x.football_enabled).map(p =>
            notify(p.chat_id,"football","match:"+m.id+":kickoff",
              (startedAgo>0?"⏰ MATCH STARTED "+startedAgo+"m AGO (ပွဲစပြီးပါပြီ)":"⏰ UPCOMING MATCH (ပွဲစတော့မည်)")+"\n"+
              displayMatch(m)+"\n"+text(m.league,70)+"\n"+matchTime(m)+
              "\nChannel assignments: /broadcasts")));
      }
      const liveNow=ms.filter(m=>m.is_live===true||m.is_finished)
        .sort((a,b)=>Number(b.is_live===true)-Number(a.is_live===true)||
          Number(b.is_featured===true)-Number(a.is_featured===true)||
          Date.parse(b.kickoff_at)-Date.parse(a.kickoff_at)); // T2-11
      // NEW-T4: durable score debounce. The in-isolate map alone lost
      // the baseline on every cold start (goals between isolates were
      // silently baselined, never alerted). nca_bot_score_state keeps
      // the last seen total per match; pre-migration the map is the
      // fallback. The alert-state claim still prevents duplicates.
      let storedScores=new Map();
      try {
        const ids=liveNow.map(m=>m.id).filter(uuidValid);
        if(ids.length){
          // T2-11: chunk in.() so >50 live matches cannot overflow URL.
          let rows=[];
          for(let i=0;i<ids.length;i+=100){
            const chunk=ids.slice(i,i+100);
            try {
              rows.push(...await database(
                "nca_bot_score_state?select=match_id,total_goals,home_score,away_score&match_id=in.("+
                chunk.join(",")+")",env));
            } catch (_) {
              rows.push(...await database(
                "nca_bot_score_state?select=match_id,total_goals&match_id=in.("+
                chunk.join(",")+")",env));
            }
          }
          storedScores=new Map(rows.map(r=>[r.match_id,
            {total:Number(r.total_goals),home:r.home_score,away:r.away_score}]));
        }
      } catch (_) { storedScores=new Map(); }
      const scoreUpdates=[];
      for(const m of liveNow){
        if(Date.now()>deadline)break;
        const total=(Number(m.home_score)||0)+(Number(m.away_score)||0);
        const stored=storedScores.get(m.id);
        const seen=stored ? stored.total : scoreSeen.get(m.id);
        const isFinal=m.is_finished===true;
        // T-34: correction = score pair changed without total rising,
        // or final score differs from last seen pair.
        const pairChanged=stored && stored.home!==undefined &&
          stored.home!==null &&
          (Number(stored.home)!==(Number(m.home_score)||0) ||
           Number(stored.away)!==(Number(m.away_score)||0));
        const isGoal=!isFinal && seen!==undefined && total>seen;
        const isCorrection=seen!==undefined && pairChanged && !isGoal;
        let delivered=true;
        if(isFinal || isGoal || isCorrection){
          const marker=(isFinal?"final":isCorrection?"correction":"goal")+
            ":"+String(seen??"-")+">"+String(m.home_score??"-")+":"+String(m.away_score??"-");
          const results=await Promise.allSettled(prefs.filter(x=>x.football_enabled).map(p =>
              notify(p.chat_id,"football","match:"+m.id+":"+marker,
                (isFinal?"🏁 FULL TIME (ပွဲပြီးပါပြီ)":isCorrection?"✏️ SCORE CORRECTION (ဂိုးပြင်ဆင်ချက်)":"⚽ GOAL (ဂိုးဝင်ပါပြီ)")+"\n"+displayMatch(m)+"\n"+
                text(m.league,70)+"\n"+matchTime(m)+
                "\nScore: "+String(m.home_score??"-")+" - "+String(m.away_score??"-")+
                "\nChannel assignments: /broadcasts")));
          delivered=results.every(r=>r.status==="fulfilled");
        }
        // T-4: on 429 keep old baseline so next pulse retries the alert.
        if(delivered){
          scoreSeen.set(m.id,total);
          if(!stored || stored.total!==total || pairChanged)
            scoreUpdates.push({match_id:m.id,total_goals:total,
              home_score:Number(m.home_score)||0,
              away_score:Number(m.away_score)||0,
              updated_at:clock().toISOString()});
        }
      }
      // Persist baselines AFTER alert attempts: a crash before this
      // re-detects next pulse, where the alert claim dedupes the send.
      if(scoreUpdates.length) {
        try {
          await writeDb("nca_bot_score_state?on_conflict=match_id","POST",
            scoreUpdates);
        } catch (_) {
          await writeDb("nca_bot_score_state?on_conflict=match_id","POST",
            scoreUpdates.map(({home_score,away_score,...rest})=>rest))
            .catch(()=>{});
        }
      }
      if(liveNow.length)
        await writeDb("nca_bot_score_state?updated_at=lt."+
          encodeURIComponent(new Date(
            clock().getTime()-3*86400000).toISOString()),"DELETE")
          .catch(()=>{});
      for(const id of [...scoreSeen.keys()])
        if(!liveNow.some(m=>m.id===id)) scoreSeen.delete(id);
    }
    } catch (_) {
      console.error(JSON.stringify({event:'telegram_pulse_football_failed'}));
    }
    // #98: daily digest once per Myanmar day in the 08:00-10:00 MMT
    // window (catches pulse downtime), deduped by alert-state claim.
    if(prefs.length && Date.now()<deadline){
      const myNow=new Date(clock().getTime()+390*60000);
      const mins=myNow.getUTCHours()*60+myNow.getUTCMinutes();
      if(mins>=480 && mins<600){
        try {
          const subs=await databaseAll(
            "nca_bot_digest_subs?select=chat_id&order=chat_id.asc",env);
          const subIds=new Set(subs.map(x=>String(x.chat_id)));
          const key="digest:"+myanmarDay(clock());
          const claimed=await database(
            "nca_bot_alert_state?select=chat_id&event_key=eq."+
            encodeURIComponent(key),env).catch(()=>[]);
          const claimedIds=new Set(claimed.map(x=>String(x.chat_id)));
          const targets=prefs.filter(p=>subIds.has(String(p.chat_id)) &&
            !claimedIds.has(String(p.chat_id)));
          if(targets.length){
            const message=await dailyDigest();
            await Promise.allSettled(targets.map(p=>
              notify(p.chat_id,"digest",key,message)));
          }
        } catch (_) {
          console.error(JSON.stringify({event:'telegram_digest_failed'}));
        }
      }
    }
    const summary={ok:true,subscribers:prefs.length,configured_subscribers:stored.length,
      skipped_subscribers:skippedSubscribers,checked,probe_errors:probeErrors,
      probe_patch_errors:probePatchErrors,probe_attempted:probeAttempted,
      probe_rotation_target:probeRotationTarget,
      probe_backlog:probeRotationTarget===null?null
        :Math.max(0,probeRotationTarget-probeAttempted),
      probe_total_lines:totalLineCount};
    console.log(JSON.stringify({event:'admin_pulse',...summary})); // T32
    return summary;
  }

  async function health(env) {
    const [channelCount, lines] = await Promise.all([
      databaseCount("channels?select=id&is_active=eq.true&limit=1"),
      cachedTable('health-lines', () => databaseAll(
        "channel_lines?select=health_status,telegram_probe_status,playback_status&is_active=eq.true&order=id.asc", env)),
    ]);
    const channels = { length: channelCount };
    const counts = { healthy: 0, slow: 0, failed: 0, unknown: 0 };
    const botProbes = { healthy: 0, slow: 0, failed: 0, unknown: 0 };
    let videoVerified = 0;
    for (const row of lines) {
      const status = String(row.health_status || "unknown").toLowerCase();
      const reachability = String(row.telegram_probe_status || "unknown").toLowerCase();
      counts[status in counts ? status : "unknown"]++;
      botProbes[reachability in botProbes ? reachability : "unknown"]++;
      if (row.playback_status === "verified") videoVerified++;
    }
    return "📊 NCA CHANNEL HEALTH\nActive channels: " + channels.length +
      "\nActive lines: " + lines.length + "\n🟢 Healthy lines: " + counts.healthy +
      "\n🟡 Slow lines: " + counts.slow + "\n🔴 Media probe FAILED: " + counts.failed +
      "\n⚪ Media probe UNKNOWN: " + counts.unknown +
      "\n🌐 Server HTTP probe FAILED: " + botProbes.failed +
      "\n🌐 Server HTTP probe UNKNOWN: " + botProbes.unknown +
      "\n▶️ Device video VERIFIED: " + videoVerified +
      (lines.truncated?"\n⚠️ Line list truncated at 5,000; counts are partial.":"")+"\n\nBot HTTP checks do not prove or disprove video playback.";
  }
  async function diagnostics(chatId){
    const [prefs,lines,stored,deliveries]=await Promise.all([
      getPrefs(chatId),lineStatuses(),
      databaseAll("nca_bot_preferences?select=chat_id,alert_enabled&alert_enabled=eq.true&order=chat_id.asc",env),
      database("nca_bot_delivery_attempts?select=outcome,error_code,created_at"+
        "&chat_id=eq."+chatId+
        "&created_at=gte."+encodeURIComponent(
          new Date(clock().getTime()-24*3600000).toISOString())+
        "&order=created_at.desc&limit=200",env),
    ]);
    const allowlist=new Set(parseAdminIds(env.TG_ADMIN_USER_IDS).ids);
    const eligible=stored.filter(x=>allowlist.has(String(x.chat_id)));
    const recent=lines.filter(l=>l.is_active && Date.parse(l.last_checked_at)>clock().getTime()-30*60000).length;
    return "🩺 NCA BOT DIAGNOSTICS\n"+
      "Alert subscriptions: "+stored.length+" configured, "+eligible.length+" authorized\n"+
      "Your alerts: "+(prefs?.alert_enabled?"ON":"OFF")+"\n"+
      "Recently checked lines (30m): "+recent+"/"+lines.filter(l=>l.is_active).length+"\n"+
      "Your delivery attempts (24h, latest "+deliveries.length+
        (deliveries.length===200?" of more":"")+"): "+
        deliveries.filter(d=>d.outcome==="sent").length+" sent, "+
        deliveries.filter(d=>d.outcome==="failed").length+" failed\n"+
      (stored.length && !eligible.length?
        "⚠️ Subscription / TG_ADMIN_USER_IDS allowlist mismatch. Check the server secret; do not share IDs or tokens in chat.\n":"")+
      "Use /testbot to verify the Telegram API and webhook.\n"+
      "A successful cron response alone does not prove alerts were delivered.";
  }
  async function testBot(){
    const [me,webhook]=await Promise.all([
      telegram("getMe",env.TG_ADMIN_BOT_TOKEN),
      telegram("getWebhookInfo",env.TG_ADMIN_BOT_TOKEN),
    ]);
    const expectedUrl=(env.SUPABASE_URL||"").replace(/\/+$/,"")+"/functions/v1/telegram-admin";
    const urlOk=webhook?.result?.url===expectedUrl;
    const username=me?.result?.username||"unknown";
    const parsed=parseAdminIds(env.TG_ADMIN_USER_IDS);
    const allowlist=parsed.ids;
    const allowlistNumeric=parsed.valid;
    const allowedUpdates=webhook?.result?.allowed_updates;
    const updatesOk=Array.isArray(allowedUpdates) &&
      ["message","callback_query","my_chat_member"].every(u=>allowedUpdates.includes(u));
    let scopeOk=null;
    try {
      const cmds=await telegram("getMyCommands",env.TG_ADMIN_BOT_TOKEN,
        {scope:{type:"chat",chat_id:allowlist[0]?Number(allowlist[0]):0}});
      scopeOk=Array.isArray(cmds?.result) && cmds.result.length>0;
    } catch (_) { scopeOk=false; }
    return "🧪 TELEGRAM CONNECTION TEST\n"+
      "Bot: @"+text(username,40)+" (is_bot: "+(me?.result?.is_bot===true?"Yes":"No")+")\n"+
      "Webhook URL matches this project: "+(urlOk?"Yes":"⚠️ NO — rerun Connect Telegram Bots")+"\n"+
      "Pending updates: "+Number(webhook?.result?.pending_update_count||0)+"\n"+
      "Allowed updates: "+(updatesOk?"OK":"⚠️ "+text(JSON.stringify(allowedUpdates||[]),80)+" — rerun Connect")+"\n"+
      "Per-chat command scope: "+(scopeOk?"OK":"⚠️ missing — rerun Connect")+"\n"+
      "Latest webhook error: "+text(webhook?.result?.last_error_message||"None reported",180)+"\n"+
      "Admin allowlist: "+allowlist.length+" entr"+(allowlist.length===1?"y":"ies")+
      (allowlistNumeric?" (all numeric)":" ⚠️ empty or non-numeric")+
      "\n\nThis reply also confirms the bot could send a message.";
  }
  async function handle(req) {
    if (req.method !== "POST") return reply({ error: "Method not allowed" }, 405);
    if (req.headers.get("x-nca-pulse-key") !== null) {
      if (!await pulseAuthorized(req)) return reply({error:"Unauthorized scheduler"},401);
      return reply(await pulse());
    }
    const token = env.TG_ADMIN_BOT_TOKEN;
    const secret = env.TG_ADMIN_WEBHOOK_SECRET;
    if (!token || !secret || !env.SUPABASE_URL || !env.SUPABASE_SERVICE_ROLE_KEY) {
      return reply({ error: "Bot not configured" }, 503);
    }
    // T11 throttle + T31 previous-secret rotation window.
    if (!secretAttemptAllowed('admin-webhook', req)) {
      return reply({ error: "Too many attempts" }, 429);
    }
    const provided = req.headers.get("X-Telegram-Bot-Api-Secret-Token");
    if (!await sameSecret(provided, secret) &&
        !(prevSecretActive(env, 'TG_ADMIN') &&
          await sameSecret(provided, env.TG_ADMIN_WEBHOOK_SECRET_PREV))) {
      noteSecretFailure('admin-webhook', req);
      return reply({ error: "Invalid webhook" }, 401);
    }
    const update = await readLimitedJson(req, { limit: 262144, fallback: null });
    if (!update || typeof update !== "object") return reply({ error: "Bad update" }, 400);
    // T25: admin blocked the bot => drop alert prefs for that chat.
    if (update.my_chat_member?.chat?.id) {
      const chatId = update.my_chat_member.chat.id;
      const status = update.my_chat_member.new_chat_member?.status;
      if (Number.isSafeInteger(chatId) && (status === 'kicked' || status === 'left') &&
          await claimChatMemberUpdate(env, fetcher, 'admin', chatId, update.update_id)) {
        await writeDb("nca_bot_preferences?chat_id=eq."+chatId,"DELETE").catch(()=>{});
        await writeDb("nca_bot_alert_state?chat_id=eq."+chatId,"DELETE").catch(()=>{});
        await writeDb("nca_bot_digest_subs?chat_id=eq."+chatId,"DELETE").catch(()=>{}); // T2-19
      }
      return reply({ ok: true });
    }
    const callback = update.callback_query;
    const message = callback?.message || update.message || update.edited_message;
    const from = callback?.from || update.message?.from || update.edited_message?.from;
    const chat = message?.chat;
    if (!chat || !from || !Number.isSafeInteger(chat.id) || !Number.isSafeInteger(from.id)) return reply({ ok: true });
    const incomingText = String(callback ? callback.data || "" : message.text || message.caption || "").trim();
    const raw = !callback ? (ADMIN_BOTTOM_COMMANDS[incomingText] || incomingText) : incomingText;
    const commandToken = raw.split(/\s+/)[0];
    const cmd = commandToken.split("@")[0].toLowerCase();
    // T25: /health@OtherBot must not trigger this bot.
    const addressedTo = commandToken.split("@")[1]?.toLowerCase();
    if (addressedTo && addressedTo !== await botUsername()) return reply({ ok: true });
    // The pairing command returns only the requesting user's OWN ID.
    // All Admin data remains inaccessible until that ID is explicitly allowlisted.
    if (chat.type !== "private" || String(chat.id) !== String(from.id)) return reply({ ok: true });
    const allowed = new Set(parseAdminIds(env.TG_ADMIN_USER_IDS).ids);
    if (!allowed.has(String(from.id))) {
      // T-10: bucket only when we actually reply; /whoami has its own
      // bucket so a prior /start cannot lock out pairing for an hour.
      const replyKind = cmd === "/whoami" ? "whoami"
        : ["/start","/menu","/help"].includes(cmd) ? "start" : null;
      if (!replyKind) return reply({ ok: true });
      if (!allowRate("telegram-admin-unauth-" + replyKind, String(chat.id), 1, 3600000))
        return reply({ ok: true, rate_limited: true });
      if (cmd === "/whoami") {
        await telegram("sendMessage", token, {
          chat_id: chat.id, text: "Your Telegram User ID: " + String(from.id) +
            "\nAdd this ID to the private Supabase secret TG_ADMIN_USER_IDS to enable Admin commands.",
        }).catch(()=>{});
      } else if (cmd === "/start" || cmd === "/menu" || cmd === "/help") {
        await telegram("sendMessage", token, {
          chat_id:chat.id,
          text:"⌨️ Old permanent keyboard hidden. This chat is not linked to NCA Private Admin.\n"+
            "Use /whoami and add your Telegram ID to TG_ADMIN_USER_IDS in Supabase Edge Function Secrets.",
          reply_markup:{remove_keyboard:true},
        }).catch(()=>{});
      }
      return reply({ ok: true });
    }
    if (cmd === "/whoami") {
      if (!allowRate("telegram-private-admin", String(chat.id), 60))
        return reply({ ok: true, rate_limited: true }); // T-10
      await telegram("sendMessage", token, {
        chat_id: chat.id, text: "Your Telegram User ID: " + String(from.id) +
          "\nThis ID is on the private Admin allowlist.",
      }).catch(()=>{});
      return reply({ ok: true });
    }
    if (!allowRate("telegram-private-admin", String(chat.id), 60) ||
        (cmd === "/build" && !allowRate("telegram-admin-build", String(chat.id), 3, 300000)) ||
        ((cmd === "/highlights" || /^hl:/.test(raw)) &&
          !allowRate("telegram-admin-highlights", String(chat.id), 4))) {
      return reply({ ok: true, rate_limited: true });
    }
    // T-28: mutation callbacks only from real callback_query, never typed.
    if (!callback && /^(?:manageon|manageoff|mapok|digest|channel|toggle|pref):/.test(raw)) {
      await telegram("sendMessage", token, { chat_id: chat.id,
        text: "Use the button in the bot message for that action (typed callback text is not accepted)." }).catch(()=>{});
      return reply({ ok: true });
    }
    if (callback && Number.isFinite(message?.date) &&
        Date.now()/1000 - message.date > 7*86400 &&
        /^(?:manageon|manageoff|toggle|mapok|digest|pref):/.test(raw)) {
      await telegram("answerCallbackQuery", token,
        { callback_query_id: callback.id, show_alert: true,
          text: "This button is old. Send /menu for fresh options." }).catch(()=>{});
      return reply({ ok: true });
    }
    const longOp = ['/apk_viewer','/apk_admin','/backup_source','/project_backup',
      '/highlights','/readiness','/stats','/health','/diagnostics','/build'].includes(cmd) ||
      /^hl:/.test(raw);
    // T25/T3-37: expired callback must not kill the command; long ops
    // get a Working toast + typing/upload action.
    if (callback && callback.id)
      await telegram("answerCallbackQuery", token, { callback_query_id: callback.id,
        ...(longOp ? { text: "Working…" } : {}) }).catch(()=>{});
    if (longOp)
      await telegram("sendChatAction", token, { chat_id: chat.id,
        action: ['/apk_viewer','/apk_admin','/backup_source','/project_backup'].includes(cmd)
          ? 'upload_document' : 'typing' }).catch(()=>{});
    // T-29: no extra "Checking…" message; Working toast + typing only.
    let responseText, keyboard, documentSent = false;
    try {
      if (cmd === "/start" || cmd === "/menu" || cmd === "/help") {
        // A Telegram message can remove the old reply keyboard OR show inline
        // buttons, not both. Send a one-time cleanup message on typed /menu.
        if (!callback && !menuCleanupSent.has(chat.id)) {
          menuCleanupSent.add(chat.id);
          if (menuCleanupSent.size > 512)
            menuCleanupSent.delete(menuCleanupSent.keys().next().value);
          // T-29: durable once-per-chat flag (cold starts included).
          let alreadyCleaned=false;
          try {
            const rows=await database("nca_bot_menu_cleanup?select=chat_id&chat_id=eq."+chat.id+"&limit=1",env);
            alreadyCleaned=rows.length>0;
            if(!alreadyCleaned)
              await writeDb("nca_bot_menu_cleanup?on_conflict=chat_id","POST",{chat_id:chat.id});
          } catch (_) { /* pre-migration: isolate set only */ }
          if(!alreadyCleaned)
            await telegram("sendMessage",token,{chat_id:chat.id,
              text:"⌨️ Old permanent keyboard removed. Open this menu with /menu.",
              reply_markup:{remove_keyboard:true}});
        }
        responseText="🛡️ NCA PRIVATE ADMIN\nChoose a tool below. This menu stays in chat, not under the typing area.\n"+
          "Use /menu any time to open it again.";
        keyboard=ADMIN_INLINE_MENU;
      } else if (cmd === "/tools") {
        responseText="🧰 NCA ADMIN TOOLS\nChoose a function. /menu returns to the main menu.";
        keyboard=ADMIN_TOOLS_MENU;
      } else if (cmd === "/apk" || cmd === "/downloads") {
        responseText = "📦 NCA APK DOWNLOADS\nSelect the latest published ARM64 release (SHA-256 checked against the feed manifest).\n" +
          "A different Android signing certificate can still block an in-place update.";
        keyboard = ADMIN_APK_MENU;
      } else if (cmd === '/backup_source' || cmd === '/project_backup') {
        if(chat.type!=='private'||String(chat.id)!==String(from.id))return reply({ok:true});
        if (background) {
          responseText="🗃️ Source backup ပို့နေပါသည်…";
          background((async()=>{
            try { await sendProjectBackup({chatId:chat.id,token,fetcher,env}); }
            catch (_) { await telegram("sendMessage",token,{chat_id:chat.id,
              text:"🗃️ Backup delivery unavailable. Try again later."}).catch(()=>{}); }
          })());
        } else { await sendProjectBackup({chatId:chat.id,token,fetcher,env});documentSent=true; }
      } else if (cmd === "/apk_viewer" || cmd === "/apk_admin") {
        const kind = cmd === "/apk_admin" ? "admin" : "viewer";
        if (background) {
          responseText="📦 APK ပို့နေပါသည်…";
          background((async()=>{
            try { await sendTelegramReleaseApk({kind,chatId:chat.id,token,fetcher,env}); }
            catch (error) { await telegram("sendMessage",token,{chat_id:chat.id,
              text:"📦 APK delivery unavailable ("+(error instanceof ReleaseDeliveryError?error.code:"error")+"). Try again later."}).catch(()=>{}); }
          })());
        } else {
          await sendTelegramReleaseApk({kind,chatId:chat.id,token,fetcher,env});
          documentSent = true;
        }
      } else if (cmd === "/highlights" || /^hl:\d{1,3}$/.test(raw)) {
        ({responseText, keyboard} = await publicHighlightMp4Links(
          cmd === "/highlights" ? 0 : Number(raw.slice(3))));
      } else if (cmd === "/testbot") {
        responseText=await testBot();
      } else if (cmd === "/diagnostics" || cmd === "/diag") {
        responseText=await diagnostics(chat.id);
      } else if (cmd === "/readiness") {
        responseText=await matchReadiness();
      } else if (cmd === "/digest" || /^digest:(on|off)$/.test(raw)) {
        const arg=raw.startsWith("digest:")?raw.split(":")[1]
          :raw.split(/\s+/)[1]?.toLowerCase();
        if(arg && arg!=="on" && arg!=="off"){
          responseText="Usage: /digest, /digest on, or /digest off.";
        } else if(arg==="on"||arg==="off"){
          try {
            if(arg==="on"){
              await writeDb("nca_bot_digest_subs?on_conflict=chat_id","POST",
                {chat_id:chat.id});
              // T-17: digest needs master alerts; enable + say so.
              const prefsBefore=await getPrefs(chat.id).catch(()=>null);
              if(!prefsBefore?.alert_enabled){
                await setPrefs(chat.id,{alert_enabled:true},from.id,"digest_alerts_on");
                responseText="📋 Daily digest ဖွင့်ပြီးပါပြီ။ Master alerts ကိုပါ ဖွင့်ပေးထားပါသည် (digest ပို့ရန် လိုအပ်သည်)။ /alerts off ဖြင့် ရပ်နိုင်သော်လည်း digest လည်း ရပ်ပါမည်။";
              }
            }
            else
              await writeDb("nca_bot_digest_subs?chat_id=eq."+chat.id,"DELETE");
            await audit(chat.id,from.id,"digest_"+arg);
            if(!responseText) responseText=arg==="on"
              ? "📋 Daily digest ဖွင့်ပြီးပါပြီ။ နေ့တိုင်း မနက် ၈ နာရီ (MMT) တွင် ယနေ့ပွဲ၊ ပျက် line နှင့် အကျဉ်းချုပ် ပို့ပါမည်။ /digest ဖြင့် ယခုလည်း ကြည့်နိုင်ပါသည်။"
              : "📋 Daily digest ပိတ်ပြီးပါပြီ။ /digest on ဖြင့် ပြန်ဖွင့်နိုင်ပါသည်။";
          } catch (_) {
            responseText="📋 Daily digest ယခု မရနိုင်သေးပါ။ နောက်မှ ထပ်ကြိုးစားပါ။";
          }
        } else {
          const on=await digestSubscribed(chat.id);
          responseText=await dailyDigest()+
            "\n\nDaily digest: "+(on?"ON (မနက် ၈ နာရီ MMT)":"OFF")+
            "\n/digest on|off ဖြင့် ဖွင့်/ပိတ်နိုင်ပါသည်။";
          keyboard={inline_keyboard:[[
            {text:on?"📋 Digest ပိတ်ရန်":"📋 Digest ဖွင့်ရန်",
             callback_data:"digest:"+(on?"off":"on")},
            {text:"🏠 Menu",callback_data:"/start"},
          ]]};
        }
      } else if (cmd === '/reports') {
        const reports=await database('nca_viewer_reports?select=created_at,channel_id,line_id,channels(name),channel_lines(label)&order=created_at.desc&limit=100',env);
        const byLine=new Map();
        for(const r of reports){
          // T2-10: group by IDs, not display names (unnamed lines merged).
          const key=(r.channel_id||'?')+':'+(r.line_id||'?');
          const label=text(r.channels?.name,70)+' • '+text(r.channel_lines?.label,50);
          const entry=byLine.get(key)||{count:0,latest:r.created_at,label};
          entry.count++; byLine.set(key,entry);
        }
        const ranked=[...byLine.entries()].sort((a,b)=>b[1].count-a[1].count);
        responseText='🚩 VIEWER LINE REPORTS (latest '+reports.length+
          (reports.length===100?' of more':'')+', grouped by line)\n'+
          (ranked.length?ranked.slice(0,20).map(([key,v])=>
            v.count+'× '+v.label+'\nlatest '+dateInMyanmar(v.latest)).join('\n\n')+
            (ranked.length>20?'\n\nShowing top 20 of '+ranked.length+' lines (latest 100 reports).':'')
            :'No recent reports.');
      } else if (cmd === "/health" || cmd === "/status") {
        responseText = await health(env);
      } else if (cmd === "/build") {
        responseText = await telegramBuildsText(fetcher, "NCA-Telegram-Admin");
      } else if (cmd === "/stats") {
        responseText = await stats();
      } else if (cmd === "/logs" || cmd === "/audit") {
        responseText = await logReport(chat.id);
      } else if (cmd === "/backup") {
        responseText = await backupReport();
      } else if (cmd === "/security") {
        const parsedUsers=parseAdminIds(env.TG_ADMIN_USER_IDS);
        const allowedUsers=parsedUsers.ids;
        const allowlistOk=parsedUsers.valid;
        responseText="🔒 NCA PRIVATE ADMIN SECURITY (verified just now)\nYour Telegram ID: "+String(from.id)+
          "\nThis chat: private, ID on allowlist ✓"+
          "\nAdmin allowlist entries: "+allowedUsers.length+
          (allowlistOk?" (all numeric)":" ⚠️ empty or non-numeric entries")+
          "\nWebhook secret: this request passed verification ✓"+
          "\nPrevious-secret rotation window: "+
          (env.TG_ADMIN_WEBHOOK_SECRET_PREV?"OPEN — delete TG_ADMIN_WEBHOOK_SECRET_PREV when rotation is done":"closed")+
          "\nRun /testbot to verify webhook URL, bot username and pending updates.";
      } else if (cmd === "/subscribe" || cmd === "/unsubscribe") {
        if(cmd==="/subscribe")
          await setPrefs(chat.id,{alert_enabled:true,monitor_enabled:true,football_enabled:true},from.id,"subscribe");
        else {
          await writeDb("nca_bot_preferences?chat_id=eq."+chat.id,"DELETE");
          // T3-33: clear dedupe state so resubscribing is not muted.
          await writeDb("nca_bot_alert_state?chat_id=eq."+chat.id,"DELETE").catch(()=>{});
          await writeDb("nca_bot_digest_subs?chat_id=eq."+chat.id,"DELETE").catch(()=>{});
          await audit(chat.id,from.id,"unsubscribe");
        }
        const prefsNow=await getPrefs(chat.id);
        responseText=prefsText(prefsNow); keyboard=prefsKeyboard(prefsNow);
        if(cmd==="/subscribe"){
          try {
            const pending=await databaseCount(
              "channel_lines?select=id&is_active=eq.true&telegram_probe_failure_streak=eq.1&limit=1");
            if(pending)responseText+="\n⚠️ "+pending+" line(s) at first probe failure; alert fires on the second consecutive failure.";
          } catch (_) {}
        }
      } else if (/^pref:(alerts|monitor|football):(on|off)$/.test(raw)) {
        const [,which,arg]=raw.split(":");
        const col={alerts:"alert_enabled",monitor:"monitor_enabled",football:"football_enabled"}[which];
        const changes={[col]:arg==="on"};
        if(arg==="on" && col!=="alert_enabled")changes.alert_enabled=true;
        await setPrefs(chat.id,changes,from.id,col+"_"+arg);
        const prefsNow=await getPrefs(chat.id);
        responseText=prefsText(prefsNow); keyboard=prefsKeyboard(prefsNow);
      } else if (["/alerts","/monitor","/football"].includes(cmd)) {
        const arg=raw.split(/\s+/)[1]?.toLowerCase();
        if(arg && arg!=="on" && arg!=="off"){
          responseText="Usage: "+cmd+" on or "+cmd+" off.\n"+prefsText(await getPrefs(chat.id));
        } else if(arg==="on"||arg==="off"){
          const col=cmd==="/alerts"?"alert_enabled":cmd==="/monitor"?"monitor_enabled":"football_enabled";
          // Turning a notification category ON must also enable the master
          // alerts switch; /alerts off remains an explicit global pause.
          const changes={[col]:arg==="on"};
          if(arg==="on" && col!=="alert_enabled")changes.alert_enabled=true;
          await setPrefs(chat.id,changes,from.id,col+"_"+arg);
        }
        if(!responseText){
          const prefsNow=await getPrefs(chat.id);
          responseText=prefsText(prefsNow); keyboard=prefsKeyboard(prefsNow);
        }
      } else if (cmd === "/matches" || cmd === "/schedule" || /^mt:\d{1,4}$/.test(raw)) {
        ({responseText,keyboard} = await matchList(cmd==="/matches"||cmd==="/schedule"?0:raw.split(":")[1]));
      } else if (cmd === "/broadcasts" || cmd === "/channelmatch" || /^bc:\d{1,4}$/.test(raw)) {
        ({responseText,keyboard} = await broadcastList(cmd==="/broadcasts"||cmd==="/channelmatch"?0:raw.split(":")[1]));
      } else if (cmd === "/match") {
        responseText = await matchDetail(raw.split(/\s+/)[1]);
      } else if (["/mapmatch","/unmapmatch","/confirmmap","/confirmunmap"].includes(cmd)) {
        ({responseText,keyboard} = await mapAction(raw,chat.id,from.id));
      } else if (/^mapok:[A-Za-z0-9_-]{8,64}$/.test(raw)) {
        ({responseText,keyboard} = await confirmMapNonce(raw.slice(6), null, chat.id, from.id));
      } else if (cmd === "/details") {
        responseText = await channelDetails(raw.split(/\s+/)[1],env);
      } else if (cmd === "/filter" || /^filter:(?:dash|hls|mp4|flv|auto|healthy|slow|failed|unknown|active|inactive):\d{1,4}$/.test(raw)) {
        const isCallback=raw.startsWith("filter:");
        const bits=raw.split(":");
        ({responseText,keyboard}=await filterChannels(isCallback?bits[1]:raw.replace(/^\/filter(?:@\w+)?/i,""),isCallback?bits[2]:0));
      } else if (cmd === "/manage" || /^manage:\d{1,4}$/.test(raw)) {
        ({responseText,keyboard}=managePage(await allChannels(),cmd==="/manage"?0:raw.split(":")[1]));
      } else if (/^(toggle|manageon|manageoff):[0-9a-f-]{36}(?::\d{1,12})?$/.test(raw)) {
        ({responseText,keyboard}=await handleToggle(raw,chat.id,from.id));
      } else if (cmd === "/channels" || /^all:\d{1,4}$/.test(raw)) {
        const rows=await channelList(env,false);
        ({responseText,keyboard}=makePage(rows,cmd==="/channels"?0:raw.split(":")[1],"all","All Channels"));
      } else if (cmd === "/categories" || /^cats:\d{1,4}$/.test(raw)) {
        const rows=await channelList(env,false);
        ({responseText,keyboard}=makeCategoryPage(rows,cmd==="/categories"?0:raw.split(":")[1]));
      } else if (/^cat:[A-Za-z0-9]{1,16}:\d{1,4}$/.test(raw)) {
        const [_,categoryKey,page]=raw.split(":");
        const rows=await channelList(env,false);
        const categories=groupCategories(rows);
        // T37 hash lookup; legacy numeric index still resolves.
        const category=(categories.find(([name])=>categoryHash(name)===categoryKey || legacyCategoryHash(name)===categoryKey) ||
          (/^\d+$/.test(categoryKey) ? categories[Number(categoryKey)] : null))?.[0];
        if(!category)responseText="Category not found. Use /categories.";
        else ({responseText,keyboard}=makePage(rows.filter(row=>
          (String(row.category||"Other").trim()||"Other")===category),
          page,"cat:"+categoryKey,category));
      } else if (cmd === "/bein" || /^bein:\d{1,4}$/.test(raw)) {
        const rows=await channelList(env,true);
        ({responseText,keyboard}=makePage(rows,cmd==="/bein"?0:raw.split(":")[1],"bein","beIN Sports"));
      } else if (cmd === "/search" || /^search:[A-Za-z0-9_-]{1,64}:\d{1,4}$/.test(raw)) {
        let query,page=0,token;
        if(cmd==="/search"){
          query=raw.replace(/^\/search(?:@\w+)?/i,"").trim();
          token=query?await searchToken(query):null;
        }else{
          const parts=raw.split(":");token=parts[1];page=parts[2];
          query=await decodeSearchToken(token);
        }
        if(cmd!=="/search"&&!query)
          responseText="🔎 This search has expired. Send /search <name> again.";
        else if(!query)responseText="🔎 Search channels\nSend /search followed by channel name.\nExample: /search sports";
        else if(!token)responseText="Search too long (max 64 bytes); use shorter text.";
        else{
          const rows=(await channelList(env,false)).filter(row=>
            String(row.name||"").toLowerCase().includes(query.toLowerCase())||
            String(row.category||"").toLowerCase().includes(query.toLowerCase()));
          ({responseText,keyboard}=makePage(rows,page,"search:"+token,"Search: "+text(query,45)));
        }
      } else if (raw.startsWith("channel:")) {
        const channelId=raw.slice("channel:".length);
        responseText=await channelDetails(channelId,env);
        keyboard={inline_keyboard:[
          [{text:"⚽ Match schedule",callback_data:"/broadcasts"},{text:"📺 All Channels",callback_data:"/channels"}],
          [{text:"🏠 Menu",callback_data:"/start"}],
        ]};
      } else {
        responseText="Unknown command. Send /menu, or use:\n"+
          BOT_COMMANDS.admin.map(c=>"/"+c.command).join(" ")+
          "\nAliases: "+BOT_COMMAND_ALIASES.admin.join(" ");
      }
    } catch (error) {
      responseText = error instanceof BackupDeliveryError && error.code === "cooldown"
        ? "🗃️ Backup was just sent. Please wait 10 minutes before requesting it again."
        : error instanceof BackupDeliveryError
        ? "🗃️ Backup delivery is busy. Try again in a minute."
        : error instanceof ReleaseDeliveryError
        ? "📦 APK delivery unavailable (" + error.code + "). No unverified file was sent. Try again later."
        : "NCA data is temporarily unavailable. Try again later.";
    }
    if (documentSent) return reply({ ok: true });
    if(callback && chat.id && message?.message_id) {
      try {
        await telegram("editMessageText",token,{
          chat_id:chat.id,message_id:message.message_id,
          text:truncateGraphemes(responseText,3900),disable_web_page_preview:true,
          reply_markup:keyboard||{inline_keyboard:[[{text:"🏠 Menu",callback_data:"/start"}]]},
        });
        return reply({ok:true});
      } catch (error) {
        if (error?.code === 'telegram_not_modified') return reply({ok:true});
        /* Old or unavailable messages use a normal reply. */
      }
    }
    // T3: reply-send failure must not force a dedup retry of a mutation.
    await telegram("sendMessage", token, {
      chat_id: chat.id, text: truncateGraphemes(responseText, 3900),
      disable_web_page_preview: true,
      ...(keyboard ? { reply_markup: keyboard } : {}),
    }).catch(() => {
      console.error(JSON.stringify({event:'admin_reply_send_failed'}));
    });
    return reply({ ok: true });
  }
  return withTelegramUpdateDedup(handle, {mode, env, fetcher});
}
