import { sameSecretDigest, secretAttemptAllowed, noteSecretFailure } from './secret_compare.mjs';
import { readLimitedBytes, readLimitedJson } from './limited_body.mjs';
import { telegramApiFetch, telegramRetryAfterMs, sleepMs } from './telegram_api.mjs';
import { safeText } from './telegram_text.mjs';
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const clean = value => safeText(value, 90);
// T30: viewer strings in English/Myanmar, chosen from Telegram language_code.
const STRINGS = {
  en: {
    unsubscribed: 'All your match reminders are cancelled. Favorite-team alerts stay on; manage them in /favs.',
    forgotten: 'Your reminders, favorite teams, line reports and delivery cooldowns stored by this bot have been deleted. (An abuse blocklist entry, if an admin added one, is kept so the block cannot be bypassed.)',
    cap: 'You have 50 reminders. Cancel an old reminder in /reminders first.',
    globalCap: 'Reminders are temporarily full. Please try again later.',
    blocked: 'This chat cannot use reminders or reports right now.',
    reportCap: 'You have sent 10 reports this hour. Please try again later.',
    reportGlobalCap: 'Reports are temporarily full. Please try again later.',
    tryLater: 'Temporarily unavailable. Please try again later.',
    remindersTitle: (n) => n + ' active reminder(s). Choose a match in /today or /schedule to add one.\n/unsubscribe cancels all reminders.',
    noReminders: 'No active reminders. Choose a match in /today or /schedule and tap Remind me.',
    cancelBtn: 'Cancel',
    cancelled: 'Reminder cancelled.',
    alreadyGone: 'That reminder is already gone.',
    started: 'This match has started or is no longer available.',
    reportPick: (name) => 'Report a broken line for ' + name + '. Select the line that failed:',
    reportConfirm: (name, label) => 'Confirm report: ' + name + ' • ' + label + '?',
    reportYes: 'Yes, report it', reportNo: 'Cancel',
    reportSaved: (name, label) => 'Report saved: ' + name + ' • ' + label + '. Thank you.',
    reportDuplicate: 'Already reported today. Thank you — the team can see it.',
    noLines: 'This channel has no active lines to report right now.',
    channelGone: 'Channel is no longer available.',
    lineGone: 'This line is no longer available.',
    moreLines: 'More lines ➡️', prevLines: '⬅️ Previous',
    showingLines: (a, b) => 'Showing lines ' + a + ' of ' + b + '.',
    reminderSet: (home, away, soon) => '🔔 Reminder set for ' + home + ' vs ' + away +
      (soon ? '. Kickoff is near, so it will arrive on the next pulse (within ~5 minutes).'
            : '. We will send it about 10 minutes before kickoff.') +
      '\n/reminders to manage; /unsubscribe to stop all.',
    openMatch: 'Open match', cancelReminder: 'Cancel reminder',
    watchMatch: 'Watch match',
    kickoffSoon: (home, away) => home + ' vs ' + away + ' is about to kick off!',
    favUsage: '⭐ Favorite team alert (opt-in): send /fav <team name>, e.g. /fav Arsenal.\nWe alert you before that team\'s published matches. /favs lists yours (max 10).',
    favAdded: (name) => '⭐ Favorite added: ' + name + '. We will alert you before their published matches. /favs to manage.',
    favSavedTyped: (name) => '⭐ Favorite saved: ' + name + '. No upcoming published match has this exact team name yet, so check the spelling matches the fixture list.',
    favExists: (name) => '⭐ ' + name + ' is already in your favorites. /favs to manage.',
    favCap: 'You have 10 favorite teams. Remove one in /favs first.',
    favPick: 'Which team did you mean? Tap one:',
    favNone: 'No favorite teams yet. Add one with /fav <team name>, e.g. /fav Arsenal.',
    favListTitle: (n) => '⭐ Your favorite teams (' + n + '/10). Tap ❌ to remove:',
    favRemoved: (name) => '⭐ Removed favorite: ' + name + '.',
    favNotFound: 'That favorite team was not found. /favs lists yours.',
    unfavUsage: 'Send /unfav <team name>, or remove from /favs.',
  },
  my: {
    unsubscribed: 'သင်၏ ပွဲသတိပေးချက်အားလုံး ပယ်ဖျက်ပြီးပါပြီ။ ကြိုက်သောအသင်း သတိပေးချက်များ ဆက်ရှိနေပါမည်၊ /favs တွင် စီမံနိုင်ပါသည်။',
    forgotten: 'ဤ bot တွင် သိမ်းထားသော သင်၏ သတိပေးချက်၊ ကြိုက်သောအသင်း၊ report နှင့် cooldown များ ဖျက်ပြီးပါပြီ။ (Admin ထည့်ထားသော abuse blocklist ရှိလျှင် ကျော်လွှား၍မရအောင် ဆက်ထားပါမည်။)',
    cap: 'သတိပေးချက် ၅၀ ခု ပြည့်နေပါပြီ။ /reminders တွင် အဟောင်းတစ်ခု အရင် ပယ်ဖျက်ပါ။',
    globalCap: 'သတိပေးချက်များ ခေတ္တပြည့်နေပါပြီ။ နောက်မှ ထပ်ကြိုးစားပါ။',
    blocked: 'ဤ chat သည် ယခု သတိပေးချက်/report သုံး၍မရပါ။',
    reportCap: 'ဤနာရီအတွင်း report ၁၀ ခု ပို့ပြီးပါပြီ။ နောက်မှ ထပ်ကြိုးစားပါ။',
    reportGlobalCap: 'Report များ ခေတ္တပြည့်နေပါပြီ။ နောက်မှ ထပ်ကြိုးစားပါ။',
    tryLater: 'ခေတ္တ မရနိုင်ပါ။ နောက်မှ ထပ်ကြိုးစားပါ။',
    remindersTitle: (n) => 'သတိပေးချက် ' + n + ' ခု ရှိပါသည်။ /today သို့မဟုတ် /schedule တွင် ပွဲရွေးပြီး ထပ်ထည့်နိုင်ပါသည်။\n/unsubscribe ဖြင့် အားလုံး ပယ်ဖျက်နိုင်ပါသည်။',
    noReminders: 'သတိပေးချက် မရှိသေးပါ။ /today သို့မဟုတ် /schedule တွင် ပွဲရွေးပြီး 🔔 သတိပေးပါ ကို နှိပ်ပါ။',
    cancelBtn: 'ပယ်ဖျက်ရန်',
    cancelled: 'သတိပေးချက် ပယ်ဖျက်ပြီးပါပြီ။',
    alreadyGone: 'ထိုသတိပေးချက် မရှိတော့ပါ။',
    started: 'ဤပွဲ စတင်ပြီးဖြစ်သည် သို့မဟုတ် မရနိုင်တော့ပါ။',
    reportPick: (name) => name + ' အတွက် ပျက်နေသော line ကို report လုပ်ပါ။ ပျက်နေသော line ကို ရွေးပါ:',
    reportConfirm: (name, label) => 'Report အတည်ပြုရန်: ' + name + ' • ' + label + ' လား?',
    reportYes: 'ဟုတ်ကဲ့၊ report လုပ်ပါ', reportNo: 'မလုပ်တော့ပါ',
    reportSaved: (name, label) => 'Report သိမ်းပြီးပါပြီ: ' + name + ' • ' + label + '။ ကျေးဇူးတင်ပါသည်။',
    reportDuplicate: 'ယနေ့ report လုပ်ပြီးသားဖြစ်သည်။ ကျေးဇူးတင်ပါသည်။',
    noLines: 'ဤ channel တွင် report လုပ်ရန် active line မရှိပါ။',
    channelGone: 'Channel မရနိုင်တော့ပါ။',
    lineGone: 'ဤ line မရနိုင်တော့ပါ။',
    moreLines: 'Line များ ထပ်ကြည့်ရန် ➡️', prevLines: '⬅️ အရင်',
    showingLines: (a, b) => 'Line ' + a + ' / ' + b + ' ပြထားပါသည်။',
    reminderSet: (home, away, soon) => '🔔 ' + home + ' vs ' + away + ' အတွက် သတိပေးချက် ထားပြီးပါပြီ။' +
      (soon ? ' ပွဲစရန် နီးနေသဖြင့် နောက် pulse (၅ မိနစ်အတွင်း) တွင် ပို့ပါမည်။'
            : ' ပွဲမစမီ ၁၀ မိနစ်ခန့်အလိုတွင် ပို့ပါမည်။') +
      '\n/reminders တွင် စီမံနိုင်ပြီး /unsubscribe ဖြင့် အားလုံး ရပ်နိုင်ပါသည်။',
    openMatch: 'ပွဲကြည့်ရန်', cancelReminder: 'သတိပေးချက် ပယ်ဖျက်ရန်',
    watchMatch: 'ပွဲကြည့်ရန်',
    kickoffSoon: (home, away) => home + ' vs ' + away + ' ပွဲ စတော့မည်!',
    favUsage: '⭐ ကြိုက်သောအသင်း သတိပေးချက် (opt-in): /fav <အသင်းအမည်> ပို့ပါ၊ ဥပမာ /fav Arsenal။\nထိုအသင်း၏ publish လုပ်ထားသော ပွဲများမစမီ သတိပေးပါမည်။ /favs တွင် စာရင်းကြည့်နိုင်ပါသည် (အများဆုံး ၁၀ သင်း)။',
    favAdded: (name) => '⭐ ကြိုက်သောအသင်း ထည့်ပြီးပါပြီ: ' + name + '။ ၎င်းတို့၏ publish လုပ်ထားသော ပွဲများမစမီ သတိပေးပါမည်။ /favs တွင် စီမံနိုင်ပါသည်။',
    favSavedTyped: (name) => '⭐ သိမ်းပြီးပါပြီ: ' + name + '။ လာမည့် publish ပွဲများတွင် ဤအသင်းအမည် အတိအကျ မတွေ့သေးပါ၊ ပွဲစာရင်းထဲက အမည်နှင့် ကိုက်မကိုက် စစ်ပါ။',
    favExists: (name) => '⭐ ' + name + ' သည် ကြိုက်သောအသင်းစာရင်းတွင် ရှိပြီးသားဖြစ်သည်။ /favs တွင် စီမံနိုင်ပါသည်။',
    favCap: 'ကြိုက်သောအသင်း ၁၀ သင်း ပြည့်နေပါပြီ။ /favs တွင် တစ်ခုအရင် ဖယ်ပါ။',
    favPick: 'ဘယ်အသင်းကို ဆိုလိုတာလဲ? တစ်ခုကို နှိပ်ပါ:',
    favNone: 'ကြိုက်သောအသင်း မရှိသေးပါ။ /fav <အသင်းအမည်> ဖြင့် ထည့်ပါ၊ ဥပမာ /fav Arsenal။',
    favListTitle: (n) => '⭐ ကြိုက်သောအသင်းများ (' + n + '/10)။ ဖယ်ရန် ❌ ကို နှိပ်ပါ:',
    favRemoved: (name) => '⭐ ကြိုက်သောအသင်း ဖယ်ပြီးပါပြီ: ' + name + '။',
    favNotFound: 'ထိုကြိုက်သောအသင်း မတွေ့ပါ။ /favs တွင် စာရင်းကြည့်ပါ။',
    unfavUsage: '/unfav <အသင်းအမည်> ပို့ပါ၊ သို့မဟုတ် /favs မှ ဖယ်ပါ။',
  },
};
export const viewerStrings = lang => STRINGS[lang === 'my' ? 'my' : 'en'];
// #29: favorite-team matching key. Letters/numbers/spaces only, so the
// key is safe inside PostgREST in.() lists and callback-free storage.
export const normalizeTeam = value => String(value || '')
  .normalize('NFC').toLowerCase().replace(/[^\p{L}\p{M}\p{N} ]/gu, ' ')
  .replace(/\s+/g, ' ').trim().slice(0, 60);
// Pre-fix keys had combining marks stripped (Myanmar names mangled);
// pulse matching also accepts that legacy form so old favorites work.
export const legacyTeamKey = value => normalizeTeam(value)
  .replace(/\p{M}/gu, '');
// T14: only a missing RPC (pre-migration) may use the racy fallback; any
// other RPC failure is a real DB problem and must surface as try-later.
export const isMissingRpc = error =>
  error?.code === 'PGRST202' || error?.status === 404;

export function createViewerFeatures({env, fetcher=fetch, clock=()=>new Date(), site}) {
  const headers = {apikey:env.SUPABASE_SERVICE_ROLE_KEY,
    Authorization:'Bearer '+env.SUPABASE_SERVICE_ROLE_KEY,'Content-Type':'application/json'};
  async function db(path, method='GET', body, prefer='return=representation') {
    const response = await fetcher(env.SUPABASE_URL.replace(/\/+$/,'')+'/rest/v1/'+path,{
      method,headers:{...headers,Prefer:prefer},
      ...(body===undefined?{}:{body:JSON.stringify(body)}),signal:AbortSignal.timeout(8000),
    });
    if (!response.ok) {
      const failure = new Error('Viewer data unavailable');
      failure.status = response.status;
      try {
        const detail = await readLimitedJson(response, {limit: 16384, fallback: null});
        if (typeof detail?.code === 'string') failure.code = detail.code.slice(0, 32);
      } catch (_) { /* status alone still classifies the failure */ }
      throw failure;
    }
    if (response.status===204) return [];
    return JSON.parse(new TextDecoder().decode(
      await readLimitedBytes(response, { limit: 1024 * 1024 })));
  }
  async function match(id) {
    if (!UUID.test(id)) return null;
    const rows=await db('matches?select=id,home_team,away_team,kickoff_at&id=eq.'+id+
      '&is_active=eq.true&is_featured=eq.true&publish_state=eq.published&deleted_at=is.null&is_finished=eq.false&limit=1');
    return rows[0]||null;
  }
  async function matchAny(id) {
    if (!UUID.test(id)) return null;
    const rows=await db('matches?select=id,home_team,away_team,kickoff_at,is_finished&id=eq.'+id+'&deleted_at=is.null&limit=1');
    return rows[0]||null;
  }
  async function remindersPage(chatId, page, t) {
    const rows=await db('nca_viewer_reminders?select=match_id,due_at&chat_id=eq.'+chatId+
      '&delivered_at=is.null&order=due_at.asc&limit=50');
    if (!rows.length) return {text:t.noReminders};
    const ids=[...new Set(rows.map(r=>r.match_id).filter(id=>UUID.test(id)))];
    const fixtures=ids.length ? await db('matches?select=id,home_team,away_team,kickoff_at&id=in.('+ids.join(',')+')') : [];
    const byId=new Map(fixtures.map(m=>[m.id,m]));
    const pageSize=10, pages=Math.max(1,Math.ceil(rows.length/pageSize));
    const current=Math.min(Math.max(page,0),pages-1);
    const slice=rows.slice(current*pageSize,current*pageSize+pageSize);
    const fmt=iso=>new Date(iso).toLocaleString('en-GB',{timeZone:'Asia/Yangon',day:'2-digit',month:'short',hour:'2-digit',minute:'2-digit',hour12:true});
    const keyboard=slice.map(r=>{
      const m=byId.get(r.match_id);
      const label=m ? clean(m.home_team)+' vs '+clean(m.away_team)+' • '+fmt(m.kickoff_at)+' MMT'
                    : fmt(r.due_at)+' MMT';
      return [{text:'❌ '+t.cancelBtn+': '+label.slice(0,60),callback_data:'cancel:'+r.match_id}];
    });
    const nav=[];
    if(current>0)nav.push({text:t.prevLines,callback_data:'reminders:'+(current-1)});
    if(current+1<pages)nav.push({text:t.moreLines,callback_data:'reminders:'+(current+1)});
    if(nav.length)keyboard.push(nav);
    return {text:t.remindersTitle(rows.length)+'\n'+(current+1)+'/'+pages,
      keyboard:{inline_keyboard:keyboard}};
  }
  // #29 favorite-team alerts (opt-in, max 10/chat). Storage is the
  // nca_viewer_favorites table; every path tolerates it being absent
  // (pre-migration) by surfacing try-later instead of crashing.
  async function favorites(chatId) {
    return db('nca_viewer_favorites?select=team_key,team_name,language_code' +
      '&chat_id=eq.' + chatId + '&order=created_at.asc&limit=10');
  }
  async function addFavorite(chatId, name, lang, t, typedOnly = false) {
    const display = clean(name).slice(0, 60);
    const key = normalizeTeam(display);
    if (key.length < 2) return {text: t.favUsage};
    // T-14: atomic cap + language refresh via RPC; legacy fallback only
    // when the RPC is missing (pre-migration).
    try {
      const outcome = await db('rpc/add_viewer_favorite', 'POST', {
        p_chat_id: chatId, p_team_key: key, p_team_name: display,
        p_language_code: lang === 'my' ? 'my' : 'en',
        p_legacy_key: legacyTeamKey(display)});
      if (outcome === 'exists') return {text: t.favExists(display)};
      if (outcome === 'cap') return {text: t.favCap};
      if (outcome === 'blocked') return {text: t.blocked};
      if (outcome !== 'ok') return {text: t.tryLater};
      return {text: typedOnly ? t.favSavedTyped(display) : t.favAdded(display)};
    } catch (error) {
      if (!isMissingRpc(error)) throw error;
    }
    const existing = await favorites(chatId);
    const dupe = existing.find(f => f.team_key === key ||
      f.team_key === legacyTeamKey(display));
    if (dupe) {
      await db('nca_viewer_favorites?chat_id=eq.' + chatId +
        '&team_key=eq.' + encodeURIComponent(dupe.team_key), 'PATCH',
        {language_code: lang === 'my' ? 'my' : 'en'}).catch(() => {});
      return {text: t.favExists(display)};
    }
    if (existing.length >= 10) return {text: t.favCap};
    const inserted = await db(
      'nca_viewer_favorites?on_conflict=chat_id,team_key', 'POST',
      {chat_id: chatId, team_key: key, team_name: display,
       language_code: lang === 'my' ? 'my' : 'en'},
      'resolution=ignore-duplicates,return=representation');
    if (Array.isArray(inserted) && !inserted.length)
      return {text: t.favExists(display)};
    return {text: typedOnly ? t.favSavedTyped(display) : t.favAdded(display)};
  }
  async function favCommand(chatId, query, lang, t) {
    const wanted = normalizeTeam(query);
    if (wanted.length < 2) return {text: t.favUsage};
    // Resolve against upcoming published fixtures so /fav arsenal saves
    // the canonical "Arsenal"; ambiguous partials offer tap choices.
    let teams = [];
    try {
      const nowMs = clock().valueOf();
      const rows = await db('matches?select=home_team,away_team' +
        '&is_active=eq.true&is_featured=eq.true&publish_state=eq.published' +
        '&deleted_at=is.null&is_finished=eq.false' +
        '&and=(kickoff_at.gte.' + new Date(nowMs - 86400000).toISOString() +
        ',kickoff_at.lte.' + new Date(nowMs + 14 * 86400000).toISOString() + ')' +
        '&order=kickoff_at.asc&limit=500');
      teams = [...new Set(rows.flatMap(m => [m.home_team, m.away_team])
        .map(name => clean(name)).filter(Boolean))];
    } catch (_) { teams = []; }
    const exact = teams.find(name => normalizeTeam(name) === wanted);
    if (exact) return addFavorite(chatId, exact, lang, t);
    const partial = teams.filter(name => {
      const key = normalizeTeam(name);
      // T-14: prefix / word-boundary only (no wanted.includes(key)).
      return key.length >= 3 && wanted.length >= 3 &&
        (key.startsWith(wanted) || key.split(' ').some(w => w.startsWith(wanted)));
    });
    if (partial.length === 1) return addFavorite(chatId, partial[0], lang, t);
    if (partial.length > 1) {
      const buttons = partial.slice(0, 8)
        .filter(name => new TextEncoder().encode('favadd:' + name).length <= 64)
        .map(name => [{text: '⭐ ' + name.slice(0, 50),
                       callback_data: 'favadd:' + name}]);
      if (buttons.length)
        return {text: t.favPick, keyboard: {inline_keyboard: buttons}};
    }
    return addFavorite(chatId, query, lang, t, true);
  }
  async function favsList(chatId, t) {
    const rows = await favorites(chatId);
    if (!rows.length) return {text: t.favNone};
    const keyboard = [];
    for (const row of rows) {
      const digest = await crypto.subtle.digest('SHA-256',
        new TextEncoder().encode(row.team_key));
      const hash = [...new Uint8Array(digest)]
        .map(b => b.toString(16).padStart(2, '0')).join('').slice(0, 16);
      keyboard.push([{text: '❌ ' + clean(row.team_name).slice(0, 50),
                      callback_data: 'unfav:' + hash}]);
    }
    return {text: t.favListTitle(rows.length),
      keyboard: {inline_keyboard: keyboard}};
  }
  async function removeFavorite(chatId, key, t) {
    const rows = await favorites(chatId);
    const row = rows.find(f => f.team_key === key);
    if (!row) return {text: t.favNotFound};
    await db('nca_viewer_favorites?chat_id=eq.' + chatId +
      '&team_key=eq.' + encodeURIComponent(key), 'DELETE');
    return {text: t.favRemoved(clean(row.team_name))};
  }
  async function handle(rawInput, chatId, lang = 'en') {
    const t = viewerStrings(lang);
    // T3-21: Telegram autocomplete appends @BotName; strip it.
    const raw = String(rawInput || '').replace(/^\/(\w+)@[A-Za-z0-9_]+/, '/$1');
    if (raw==='/forgetme') {
      // T-11/T2-8: favorites FIRST (so a concurrent pulse cannot
      // recreate reminders), then the rest, then a second sweep.
      // Only a missing-table error is forgiven; real failures surface.
      const deleteFavorites = async () => {
        try {
          await db('nca_viewer_favorites?chat_id=eq.'+chatId,'DELETE');
        } catch (error) {
          if (error?.code !== '42P01' && error?.status !== 404) throw error;
        }
      };
      try {
        await deleteFavorites();
        await db('nca_viewer_reminders?chat_id=eq.'+chatId,'DELETE');
        await db('nca_viewer_reports?chat_id=eq.'+chatId,'DELETE');
        await db('nca_bot_delivery_cooldown?chat_id=eq.'+chatId,'DELETE')
          .catch(() => {}); // pre-migration table absent
        await deleteFavorites();
        await db('nca_viewer_reminders?chat_id=eq.'+chatId,'DELETE');
      } catch (_) {
        return {text:t.tryLater};
      }
      return {text:t.forgotten};
    }
    // #29 favorite teams. Pre-migration (table absent) => try-later.
    try {
      if (raw === '/favs') return await favsList(chatId, t);
      if (raw.startsWith('favadd:'))
        return await addFavorite(chatId, raw.slice(7), lang, t);
      if (raw.startsWith('unfav:')) {
        const rows = await favorites(chatId);
        for (const row of rows) {
          const digest = await crypto.subtle.digest('SHA-256',
            new TextEncoder().encode(row.team_key));
          const hash = [...new Uint8Array(digest)]
            .map(b => b.toString(16).padStart(2, '0')).join('').slice(0, 16);
          if (hash === raw.slice(6))
            return await removeFavorite(chatId, row.team_key, t);
        }
        return {text: t.favNotFound};
      }
      const favTyped = raw.match(/^\/(fav|unfav)(?:\s+([\s\S]+))?$/);
      if (favTyped) {
        const query = (favTyped[2] || '').trim();
        if (favTyped[1] === 'fav')
          return query ? await favCommand(chatId, query, lang, t)
                       : {text: t.favUsage};
        return query ? await removeFavorite(chatId, normalizeTeam(query), t)
                     : {text: t.unfavUsage};
      }
    } catch (_) {
      if (/^\/(fav|favs|unfav)(\s|$)/.test(raw) ||
          raw.startsWith('favadd:') || raw.startsWith('unfav:'))
        return {text: t.tryLater};
      throw _;
    }
    if (raw==='/reminders' || raw==='/unsubscribe') {
      if (raw==='/unsubscribe') {
        await db('nca_viewer_reminders?chat_id=eq.'+chatId,'DELETE');
        return {text:t.unsubscribed};
      }
      return remindersPage(chatId, 0, t);
    }
    const remindersNav=raw.match(/^reminders:(\d{1,3})$/);
    if (remindersNav) return remindersPage(chatId, Number(remindersNav[1]), t);
    const action=raw.match(/^(remind|cancel|report|broken|brokenok):([0-9a-f-]{36})(?::\d{1,3})?$/i);
    if (!action) return null;
    const [,kind,id]=action;
    if (kind==='remind' || kind==='cancel') {
      if (kind==='cancel') {
        // #29: tombstone (delivered_at) instead of DELETE, so the
        // favorite-team scan cannot recreate a reminder the user just
        // cancelled for the same match. Re-reminding resets it via RPC.
        const deleted=await db('nca_viewer_reminders?chat_id=eq.'+chatId+
          '&match_id=eq.'+id+'&delivered_at=is.null','PATCH',
          {delivered_at:clock().toISOString(),retry_after:null});
        return {text:Array.isArray(deleted)&&deleted.length?t.cancelled:t.alreadyGone};
      }
      const fixture=await match(id);
      const kickoff=new Date(fixture?.kickoff_at).valueOf();
      if (!fixture || !Number.isFinite(kickoff) || kickoff<=clock().valueOf())
        return {text:t.started};
      const dueAt=new Date(Math.max(clock().valueOf(),kickoff-10*60000)).toISOString();
      // Atomic cap via RPC (Backend-16/T14/T15). The racy check-then-insert
      // fallback runs only when the RPC is missing (pre-migration); other
      // failures surface as try-later instead of silently exceeding caps.
      let outcome=null;
      try {
        outcome=await db('rpc/add_viewer_reminder','POST',{
          p_chat_id:chatId,p_match_id:id,p_due_at:dueAt});
      } catch (error) {
        if (!isMissingRpc(error)) return {text:t.tryLater};
        console.error(JSON.stringify({event:'viewer_reminder_rpc_missing_fallback'}));
        outcome=null;
      }
      if (outcome!==null && !['ok','exists','cap','global_cap','blocked'].includes(outcome))
        return {text:t.tryLater};
      if (outcome==='cap') return {text:t.cap};
      if (outcome==='global_cap') return {text:t.globalCap};
      if (outcome==='blocked') return {text:t.blocked};
      if (outcome===null) {
        const count=await db('nca_viewer_reminders?select=match_id&chat_id=eq.'+chatId+'&delivered_at=is.null&limit=50');
        if (count.length>=50 && !count.some(r=>r.match_id===id)) return {text:t.cap};
        await db('nca_viewer_reminders?on_conflict=chat_id,match_id','POST',{
          chat_id:chatId,match_id:id,due_at:dueAt,
        },'resolution=ignore-duplicates,return=representation');
      }
      // NEW-T5: remember the chat language so the pulse message/button
      // are localized too. Pre-migration column absent => ignored.
      await db('nca_viewer_reminders?chat_id=eq.'+chatId+'&match_id=eq.'+id,
        'PATCH',{language_code:lang==='my'?'my':'en'}).catch(()=>{});
      const soon = kickoff - clock().valueOf() <= 10*60000;
      return {text:t.reminderSet(clean(fixture.home_team),
          clean(fixture.away_team), soon),
        keyboard:{inline_keyboard:[[{text:t.openMatch,url:site+'?match='+id},
          {text:t.cancelReminder,callback_data:'cancel:'+id}]]}};
    }
    if (kind==='report') {
      const channels=await db('channels?select=id,name&id=eq.'+id+'&is_active=eq.true&limit=1');
      if (!channels.length) return {text:t.channelGone};
      const pageMatch=String(rawInput).match(/:(\d{1,3})$/);
      const page=pageMatch && String(rawInput).split(':').length>2 ? Number(pageMatch[1]) : 0;
      const all=await db('channel_lines?select=id,label&channel_id=eq.'+id+'&is_active=eq.true&order=sort_order.asc,id.asc&limit=1000');
      if (!all.length) return {text:t.noLines};
      const pageSize=10, pages=Math.max(1,Math.ceil(all.length/pageSize));
      const current=Math.min(Math.max(page,0),pages-1);
      const slice=all.slice(current*pageSize,current*pageSize+pageSize);
      const keyboard=slice.map((l,i)=>[{text:clean(l.label)||'Line '+(current*pageSize+i+1),callback_data:'broken:'+l.id}]);
      const nav=[];
      if(current>0)nav.push({text:t.prevLines,callback_data:'report:'+id+':'+(current-1)});
      if(current+1<pages)nav.push({text:t.moreLines,callback_data:'report:'+id+':'+(current+1)});
      if(nav.length)keyboard.push(nav);
      return {text:t.reportPick(clean(channels[0].name))+'\n'+t.showingLines(slice.length,all.length),
        keyboard:{inline_keyboard:keyboard}};
    }
    const lines=await db('channel_lines?select=id,channel_id,label&id=eq.'+id+'&is_active=eq.true&limit=1');
    const line=lines[0];
    if (!line) return {text:t.lineGone};
    const channels=await db('channels?select=id,name&id=eq.'+line.channel_id+'&is_active=eq.true&limit=1');
    if (!channels.length) return {text:t.channelGone};
    if (kind==='broken') {
      return {text:t.reportConfirm(clean(channels[0].name),clean(line.label)),
        keyboard:{inline_keyboard:[[
          {text:t.reportYes,callback_data:'brokenok:'+id},
          {text:t.reportNo,callback_data:'report:'+line.channel_id},
        ]]}};
    }
    let outcome=null;
    try {
      outcome=await db('rpc/add_viewer_report','POST',{
        p_chat_id:chatId,p_channel_id:line.channel_id,p_line_id:id});
    } catch (error) {
      if (!isMissingRpc(error)) return {text:t.tryLater};
      console.error(JSON.stringify({event:'viewer_report_rpc_missing_fallback'}));
      outcome=null;
    }
    if (outcome!==null && !['ok','duplicate','cap','global_cap','blocked'].includes(outcome))
      return {text:t.tryLater};
    if (outcome==='duplicate') return {text:t.reportDuplicate};
    if (outcome==='cap') return {text:t.reportCap};
    if (outcome==='global_cap') return {text:t.reportGlobalCap};
    if (outcome==='blocked') return {text:t.blocked};
    if (outcome===null) {
      const recent=await db('nca_viewer_reports?select=id&chat_id=eq.'+chatId+'&created_at=gte.'+
        new Date(clock().valueOf()-3600000).toISOString()+'&limit=10');
      if (recent.length>=10) return {text:t.reportCap};
      const inserted=await db('nca_viewer_reports?on_conflict=chat_id,line_id,report_day','POST',{
        chat_id:chatId,channel_id:line.channel_id,line_id:id,
      },'resolution=ignore-duplicates,return=representation');
      if (Array.isArray(inserted) && !inserted.length)
        return {text:t.reportDuplicate};
    }
    return {text:t.reportSaved(clean(channels[0].name),clean(line.label))};
  }
  // T17: cache the scheduler secret hash in-isolate for 5 minutes so the
  // 2-minute pulse does not read it from the DB every time. Rotation takes
  // effect within 5 minutes (documented in docs/telegram-bots-setup.md).
  let schedulerHashCache = null;
  async function pulse(req) {
    const key=req.headers.get('x-nca-viewer-pulse-key')||'';
    if (!/^[a-f0-9]{64}$/.test(key)) return Response.json({error:'Unauthorized'}, {status:401});
    if (!secretAttemptAllowed('viewer-pulse', req)) return Response.json({error:'Too many attempts'}, {status:429});
    if (!schedulerHashCache || Date.now()-schedulerHashCache.at >= 300000) {
      let stored;
      try {
        stored=await db('nca_viewer_scheduler?select=secret_sha256,prev_secret_sha256,prev_expires_at&id=eq.1');
      } catch (error) {
        if (isMissingRpc(error) || error?.code === '42703') {
          try { stored=await db('nca_viewer_scheduler?select=secret_sha256&id=eq.1'); }
          catch (_) { return Response.json({error:'Scheduler store unavailable'}, {status:503}); }
        } else {
          // T-3: DB error is 503 JSON, not an unhandled 500.
          return Response.json({error:'Scheduler store unavailable'}, {status:503});
        }
      }
      const row=stored[0]||{};
      // T-36: never cache a null hash (new row must work immediately).
      schedulerHashCache=row.secret_sha256
        ? {at:Date.now(),hash:row.secret_sha256,
           prevHash:row.prev_secret_sha256||null,
           prevExpiresAt:row.prev_expires_at||null}
        : null;
      if (!schedulerHashCache) {
        noteSecretFailure('viewer-pulse', req);
        return Response.json({error:'Unauthorized'}, {status:401});
      }
    }
    const prevOk = schedulerHashCache.prevHash &&
      (!schedulerHashCache.prevExpiresAt ||
       Date.parse(schedulerHashCache.prevExpiresAt) > Date.now()) &&
      await sameSecretDigest(key, schedulerHashCache.prevHash);
    if (!prevOk && !(await sameSecretDigest(key, schedulerHashCache.hash))) {
      noteSecretFailure('viewer-pulse', req);
      return Response.json({error:'Unauthorized'}, {status:401});
    }
    if (!env.TG_VIEWER_BOT_TOKEN) return Response.json({error:'Bot not configured'}, {status:503});
    const now=clock();
    // #29: favorite-team scan first. Matches kicking off within
    // [-4m,+15m] get a due-now reminder row per opted-in chat
    // (ignore-duplicates: an existing manual reminder, a delivered
    // one, or a cancelled tombstone all suppress a second alert).
    // The delivery loop below then sends it in this same pulse.
    // Pre-migration (favorites table absent) this is a silent no-op.
    let favoriteQueued=0;
    try {
      const from=new Date(now.valueOf()-4*60000).toISOString();
      const to=new Date(now.valueOf()+15*60000).toISOString();
      const soon=await db('matches?select=id,home_team,away_team,kickoff_at'+
        '&is_active=eq.true&is_featured=eq.true&publish_state=eq.published'+
        '&deleted_at=is.null&is_finished=eq.false'+
        '&and=(kickoff_at.gte.'+from+',kickoff_at.lte.'+to+')'+
        '&order=kickoff_at.asc&limit=50');
      if (soon.length) {
        const keys=[...new Set(soon.flatMap(m=>
          [normalizeTeam(m.home_team),normalizeTeam(m.away_team),
           legacyTeamKey(m.home_team),legacyTeamKey(m.away_team)]))]
          .filter(k=>k.length>=2);
        // T-1: paginate ALL followers (chat_id order), no silent 1000 cut.
        const favs=[];
        for (let offset=0; keys.length && offset<20000; offset+=1000) {
          const page=await db(
            'nca_viewer_favorites?select=chat_id,team_key,language_code'+
            '&team_key=in.('+keys.map(k=>encodeURIComponent('"'+k+'"')).join(',')+
            ')&order=chat_id.asc,team_key.asc&limit=1000&offset='+offset);
          favs.push(...page);
          if (page.length<1000) break;
          if (offset+1000>=20000)
            console.error(JSON.stringify({event:'viewer_favorite_scan_truncated',cap:20000}));
        }
        const inserts=[];
        for (const m of soon) {
          const matchKeys=new Set([normalizeTeam(m.home_team),
            normalizeTeam(m.away_team),legacyTeamKey(m.home_team),
            legacyTeamKey(m.away_team)]);
          for (const f of favs) {
            if (!matchKeys.has(f.team_key)) continue;
            inserts.push({chat_id:f.chat_id,match_id:m.id,
              due_at:now.toISOString(),
              language_code:f.language_code==='en'?'en':'my'});
          }
        }
        // T-1: queue via RPC enforcing blocklist + per-chat/global caps;
        // direct insert only pre-migration (RPC missing).
        for (let i=0;i<inserts.length;i+=1000) {
          const chunk=inserts.slice(i,i+1000);
          try {
            const queued=await db('rpc/queue_favorite_reminders','POST',
              {p_rows:chunk});
            favoriteQueued+=Number(queued)||0;
          } catch (error) {
            if (!isMissingRpc(error)) throw error;
            const inserted=await db(
              'nca_viewer_reminders?on_conflict=chat_id,match_id',
              'POST',chunk,'resolution=ignore-duplicates,return=representation');
            favoriteQueued+=Array.isArray(inserted)?inserted.length:0;
          }
        }
        if (inserts.length>favoriteQueued)
          console.log(JSON.stringify({event:'viewer_favorite_queue_skipped',
            wanted:inserts.length,queued:favoriteQueued}));
      }
    } catch (_) {
      console.error(JSON.stringify({event:'viewer_favorite_scan_failed'}));
    }
    // NEW-T2: drain the backlog inside one pulse instead of 20/pulse
    // (5-minute cadence meant >100 due reminders for one popular match
    // arrived after kickoff). Batches of 100 until the time budget or
    // an empty/short batch; claimed rows set retry_after=+2m so the
    // next batch query cannot re-fetch rows already handled here.
    let delivered=0, processed=0, failed=0;
    const sendTimes=[]; // T-5 token bucket ~25 msg/s, burst allowed
    const started=performance.now();
    const fixtureCache=new Map();
    const fixtureFor=async id=>{
      if (!fixtureCache.has(id)) fixtureCache.set(id,match(id));
      try { return await fixtureCache.get(id); }
      catch (error) { fixtureCache.delete(id); throw error; }
    };
    for (let batch=0; batch<20 && performance.now()-started<38000; batch++) {
    const dueBase='nca_viewer_reminders?delivered_at=is.null&due_at=lte.'+
      now.toISOString()+'&or=(retry_after.is.null,retry_after.lt.'+
      now.toISOString()+')&order=due_at.asc&limit=100';
    let rows;
    try { rows=await db('nca_viewer_reminders?select=chat_id,match_id,language_code&'+
      dueBase.split('?')[1]+'&blocked_at=is.null'); }
    catch (_) {
      try { rows=await db('nca_viewer_reminders?select=chat_id,match_id&'+
        dueBase.split('?')[1]+'&blocked_at=is.null'); }
      catch (_) { rows=await db('nca_viewer_reminders?select=chat_id,match_id&'+
        dueBase.split('?')[1]); } // pre-migration columns absent
    }
    if (!rows.length) break;
    processed+=rows.length;
    const queue=[...rows];
    // 16 senders: a popular match can queue >600 reminders for one
    // kickoff; at 8 workers the 38s budget drained only ~300 and the
    // rest arrived after kickoff. Telegram allows ~30 msg/s globally,
    // and each worker also does two DB round-trips, so 16 stays inside.
    const workers=Array.from({length:Math.min(16,queue.length)},async()=>{
    while(queue.length){
      const r=queue.shift();
      if (performance.now()-started>38000) return;
      const path='nca_viewer_reminders?chat_id=eq.'+r.chat_id+'&match_id=eq.'+r.match_id;
      try {
      // Claim a short delivery lease so overlapping scheduler calls cannot send twice.
      // T3-24: claim errors are per-reminder, never pulse-fatal.
      const claim=await db(path+'&delivered_at=is.null&or=(retry_after.is.null,retry_after.lt.'+now.toISOString()+')','PATCH',
        {retry_after:new Date(now.valueOf()+2*60000).toISOString()});
      if (!claim.length) continue;
        const fixture=await fixtureFor(r.match_id);
        if (!fixture) {
          // T3-24: unfeatured/unpublished is not "gone" -- keep the
          // reminder until kickoff in case it is re-featured.
          const any=await matchAny(r.match_id).catch(()=>null);
          if (any && !any.is_finished &&
              new Date(any.kickoff_at).valueOf()>now.valueOf()) {
            await db(path,'PATCH',{retry_after:new Date(Math.min(
              new Date(any.kickoff_at).valueOf(),
              now.valueOf()+30*60000)).toISOString()}).catch(()=>{});
            continue;
          }
          await db(path,'DELETE'); continue;
        }
        if (new Date(fixture.kickoff_at).valueOf()<now.valueOf()-5*60000) {
          await db(path,'DELETE'); continue;
        }
        if (new Date(fixture.kickoff_at).valueOf()>now.valueOf()+10*60000) {
          await db(path,'PATCH',{due_at:new Date(new Date(fixture.kickoff_at).valueOf()-10*60000).toISOString(),retry_after:null});
          continue;
        }
        // NEW-T5: localized message/button; legacy rows without a
        // stored language default to Myanmar (primary audience).
        const rt=viewerStrings(r.language_code==='en'?'en':'my');
        const sendOnce=async()=>{
          const nowMs=Date.now();
          while (sendTimes.length && sendTimes[0]<=nowMs-1000) sendTimes.shift();
          if (sendTimes.length>=25) await sleepMs(sendTimes[0]+1000-nowMs);
          sendTimes.push(Date.now());
          const res=await telegramApiFetch(fetcher,env.TG_VIEWER_BOT_TOKEN,'sendMessage',{
            method:'POST',headers:{'Content-Type':'application/json'},signal:AbortSignal.timeout(8000),
            body:JSON.stringify({chat_id:r.chat_id,text:'🔔 '+
              rt.kickoffSoon(clean(fixture.home_team),clean(fixture.away_team))+
              '\n'+new Date(fixture.kickoff_at).toLocaleString('en-GB',{timeZone:'Asia/Yangon'})+' MMT',
              reply_markup:{inline_keyboard:[[{text:rt.watchMatch,url:site+'?match='+r.match_id}]]}}),
          });
          const body=await readLimitedJson(res,{limit:262144,fallback:null});
          return {res,body};
        };
        let {res:result,body:json}=await sendOnce();
        // T-5: honour retry_after once inside this pulse.
        const retryMs=telegramRetryAfterMs(result.status,json);
        if (retryMs!==null && performance.now()-started+retryMs<38000) {
          await sleepMs(retryMs);
          ({res:result,body:json}=await sendOnce());
        }
        if (result.status===403) {
          // T17: chat blocked the bot. Mark reminders blocked (retained,
          // cleared on unblock/remind) instead of deleting future ones.
          try {
            await db('nca_viewer_reminders?chat_id=eq.'+r.chat_id+'&delivered_at=is.null',
              'PATCH',{blocked_at:clock().toISOString()});
          } catch (_) {
            await db(path,'PATCH',{retry_after:new Date(now.valueOf()+7*86400000).toISOString()});
          }
          continue;
        }
        if (!result.ok || !json.ok) throw new Error('Retry delivery');
        try {
          await db(path,'PATCH',{delivered_at:clock().toISOString()});
        } catch (_) {
          // T17: sent but not recorded. Push the retry lease far out so the
          // next pulse does not resend; at-least-once remains documented.
          await db(path,'PATCH',{retry_after:new Date(now.valueOf()+86400000).toISOString()})
            .catch(()=>{});
          console.error(JSON.stringify({event:'viewer_reminder_delivered_patch_failed'}));
        }
        delivered++;
      } catch (_) { failed++; /* Lease permits a bounded retry later. */ }
    }
    });
    await Promise.allSettled(workers);
    if (rows.length<100) break;
    }
    console.log(JSON.stringify({event:'viewer_reminder_pulse',
      due:processed,delivered,failed,favorite_queued:favoriteQueued}));
    // T2-24: all-failed pulse is not ok.
    if (processed>0 && delivered===0 && failed>=processed)
      return Response.json({ok:false,delivered,failed},{status:503});
    return Response.json({ok:true,delivered,failed});
  }
  return {handle,pulse};
}
