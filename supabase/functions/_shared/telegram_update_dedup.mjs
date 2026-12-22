// Lease Telegram update IDs durably across independent Edge Function instances.
//
// T22: only mutations and expensive commands pay for a dedup claim (and a
// DB write). Read-only commands fail open under the per-chat rate limit in
// the handlers, so a dedup-store outage no longer takes the whole bot down
// and menu taps stop writing rows. Expensive read-only commands (/build,
// /testbot, /highlights) are deduped when the store is up but still fail
// open if the claim itself cannot be made.
// T3: the DB lease is 10 minutes (migration 20261221090000), longer than
// the worst APK/backup handler budget (~150s), and a completion-PATCH
// failure after a successful handler returns 200 instead of forcing a
// Telegram retry that would re-run the mutation.
// T31: the previous webhook secret is accepted during rotation via
// <PREFIX>_WEBHOOK_SECRET_PREV so queued updates are not lost.
import { readLimitedJson, readLimitedText } from './limited_body.mjs';
import { sameSecret } from './secret_compare.mjs';
import { allowRate } from './rate_limit.mjs';
import { telegramApiFetch } from './telegram_api.mjs';
import { parseAdminIds, prevSecretActive } from './telegram_shared.mjs';

const MUTATIONS = {
  viewer: new Set(['/apk', '/download', '/unsubscribe', '/forgetme',
    '/fav', '/unfav']),
  admin: new Set([
    '/apk_viewer', '/apk_admin', '/backup_source', '/project_backup',
    '/subscribe', '/unsubscribe', '/alerts', '/monitor', '/football',
    '/confirmmap', '/confirmunmap', '/digest', '/mapmatch', '/unmapmatch',
  ]),
};
// T3-14: every command that loads whole tables / many rows is expensive,
// so a Telegram retry cannot re-run it and the pre-claim bucket applies.
const EXPENSIVE_READS = {
  viewer: new Set(['/build', '/channels', '/today', '/live', '/schedule',
    '/search', '/favs']),
  admin: new Set(['/build', '/testbot', '/highlights', '/stats', '/health',
    '/status', '/readiness', '/broadcasts', '/channelmatch', '/diagnostics',
    '/diag', '/logs', '/audit', '/filter', '/matches', '/schedule',
    '/channels', '/categories', '/bein', '/search', '/manage', '/reports',
    '/backup', '/match', '/details']),
};
const MUTATION_CALLBACK = {
  viewer: /^(?:(?:remind|cancel|brokenok):[0-9a-f-]{36}|favadd:.{1,60}|unfav:[0-9a-f]{16})$/i,
  admin: /^(?:(?:manageon|manageoff):[0-9a-f-]{36}(?::\d{1,12})?|mapok:[A-Za-z0-9_-]{8,64}|digest:(?:on|off)|pref:(?:alerts|monitor|football):(?:on|off))$/i,
};
// T-8: report:/broken: load up to 1000 lines, reminders: pages DB rows,
// channel:/toggle: run several queries -- all expensive for dedup/rate.
const EXPENSIVE_CALLBACK = {
  viewer: /^(?:feed:(?:today|live|schedule):\d{1,4}|(?:report|broken):[0-9a-f-]{36}(?::\d{1,3})?|reminders:\d{1,3})$/i,
  admin: /^(?:hl:\d{1,3}|all:\d{1,4}|cats:\d{1,4}|cat:[A-Za-z0-9]{1,16}:\d{1,4}|bein:\d{1,4}|search:[A-Za-z0-9_-]{1,64}:\d{1,4}|filter:[a-z]+:\d{1,4}|manage:\d{1,4}|bc:\d{1,4}|mt:\d{1,4}|channel:[0-9a-f-]{36}|toggle:[0-9a-f-]{36})$/i,
};

export function telegramUpdateNeedsDedup(mode, raw) {
  const text = String(raw || '').trim();
  // T-8/T2-25: deep-link mutations (/start[@Bot] remind_<uuid> etc).
  if (mode === 'viewer' &&
      /^\/start(?:@[A-Za-z0-9_]+)?\s+(?:remind|report)_[0-9a-f-]{36}$/i.test(text))
    return 'mutation';
  const command = text.split(/\s+/)[0].split('@')[0].toLowerCase();
  if (MUTATIONS[mode]?.has(command)) return 'mutation';
  if (MUTATION_CALLBACK[mode]?.test(String(raw || '').trim())) return 'mutation';
  if (EXPENSIVE_READS[mode]?.has(command)) return 'expensive';
  if (EXPENSIVE_CALLBACK[mode]?.test(String(raw || '').trim())) return 'expensive';
  return null;
}

export function withTelegramUpdateDedup(handler, {mode, env, fetcher = fetch}) {
  return async (req) => {
    const prefix = mode === 'viewer' ? 'TG_VIEWER' : 'TG_ADMIN';
    const provided = req.headers.get('X-Telegram-Bot-Api-Secret-Token');
    const secretOk = env[prefix+'_WEBHOOK_SECRET'] &&
      (await sameSecret(provided, env[prefix+'_WEBHOOK_SECRET']) ||
       (prevSecretActive(env, prefix) &&
        await sameSecret(provided, env[prefix+'_WEBHOOK_SECRET_PREV'])));
    if (req.method !== 'POST' || !env.SUPABASE_URL || !env.SUPABASE_SERVICE_ROLE_KEY ||
        !env[prefix+'_BOT_TOKEN'] || !secretOk) {
      return handler(req);
    }
    const update = await readLimitedJson(req.clone(), { limit: 262144, fallback: null });
    if (!Number.isSafeInteger(update?.update_id) || update.update_id < 0) return handler(req);
    const message = update.callback_query?.message || update.message ||
      update.edited_message;
    const from = update.callback_query?.from || update.message?.from ||
      update.edited_message?.from;
    if (!message?.chat || !from) return handler(req);
    // Keep pairing and unauthorized commands free of database access.
    if (mode === 'admin' && (message.chat.type !== 'private' ||
        String(message.chat.id) !== String(from.id) ||
        !parseAdminIds(env.TG_ADMIN_USER_IDS).ids.includes(String(from.id)))) {
      return handler(req);
    }
    const raw = String(update.callback_query?.data ?? update.message?.text ??
      update.message?.caption ?? update.edited_message?.text ??
      update.edited_message?.caption ?? '').trim();
    const kind = telegramUpdateNeedsDedup(mode, raw);
    if (!kind) return handler(req);
    // T3-14: per-chat + global bucket BEFORE the claim DB write, so a
    // flood of unique update_ids cannot write rows past the rate limit.
    // T2-28: match the handler bucket (60/min admin, 30 viewer) so the
    // dedup layer never silently drops what the handler would accept;
    // one notice per minute instead of silent drops.
    const perChat = mode === 'admin' ? 60 : 30;
    if (!allowRate('telegram-dedup-' + mode, String(message.chat.id), perChat) ||
        !allowRate('telegram-dedup-global-' + mode, 'all', 600)) {
      if (allowRate('telegram-dedup-notice-' + mode, String(message.chat.id), 1)) {
        try {
          await telegramApiFetch(fetcher, env[prefix+'_BOT_TOKEN'],
            'sendMessage', {method:'POST',
              headers:{'Content-Type':'application/json'},
              body:JSON.stringify({chat_id:message.chat.id,
                text:'ခဏစောင့်ပါ၊ တစ်မိနစ်ခန့်ကြာမှ ထပ်ကြိုးစားပါ။ / Slow down — try again in a minute.'}),
              signal:AbortSignal.timeout(8000)});
        } catch (_) { /* notice is best effort */ }
      }
      return Response.json({ok:true, rate_limited:true});
    }

    const claim = crypto.randomUUID();
    const base = env.SUPABASE_URL.replace(/\/+$/, '')+'/rest/v1/';
    const headers = {'Content-Type':'application/json',apikey:env.SUPABASE_SERVICE_ROLE_KEY,
      Authorization:'Bearer '+env.SUPABASE_SERVICE_ROLE_KEY};
    const run = async(path,method,body) => {
      const response = await fetcher(base+path,{method,headers,body:JSON.stringify(body),
        signal:AbortSignal.timeout(8000)});
      if (!response.ok) throw new Error('Update store unavailable');
      return response;
    };
    const path = 'nca_bot_updates?bot=eq.'+mode+'&update_id=eq.'+update.update_id+'&claim=eq.'+claim;
    let claimed = false;
    try {
      const claimResponse = await run('rpc/claim_nca_bot_update','POST',{
        p_bot:mode,p_update_id:update.update_id,p_claim:claim,
      });
      let result = null;
      try { result = JSON.parse(await readLimitedText(claimResponse, { limit: 65536 })); }
      catch { result = null; }
      if (result === 'completed') return Response.json({ok:true,duplicate:true});
      if (result !== 'claimed') return Response.json({error:'Update in progress'}, {status:503});
      claimed = true;
      const response = await handler(req);
      if (!response.ok) throw new Error('Update not completed');
      try {
        // T3-15: verify the completion PATCH actually matched our claim;
        // a 0-row result means the lease expired and another claim owns
        // the update now -- log it instead of assuming success.
        const done = await fetcher(base+path,{method:'PATCH',
          headers:{...headers,Prefer:'return=representation'},
          body:JSON.stringify({completed:true}),
          signal:AbortSignal.timeout(8000)});
        const rows = done.ok
          ? await readLimitedJson(done,{limit:65536,fallback:null,allowArray:true}) : null;
        if (!Array.isArray(rows) || rows.length === 0)
          console.error(JSON.stringify({
            event:'telegram_dedup_completion_no_row', bot:mode,
          }));
      } catch (_) {
        // T3: handler already succeeded; forcing a retry would re-run the
        // mutation. Acknowledge and let the lease expire (the completed
        // flag is reconciled by retention; mutations are idempotent).
        console.error(JSON.stringify({
          event:'telegram_dedup_completion_failed', bot:mode,
        }));
      }
      return response;
    } catch (_) {
      if (!claimed && kind === 'expensive') return handler(req);
      if (claimed) {
        // T3-15: shorten the lease to a 45s retry-after instead of
        // pinning the update for the full 10 minutes, and tell the user
        // (best effort) instead of staying silent. The claim row is
        // kept, so a retry inside 45s still cannot double-apply.
        try {
          await run(path,'PATCH',{
            locked_until:new Date(Date.now()+45000).toISOString(),
          });
        } catch (_) { /* lease expiry remains the fallback */ }
        try {
          await telegramApiFetch(fetcher, env[prefix+'_BOT_TOKEN'],
            'sendMessage', {method:'POST',
              headers:{'Content-Type':'application/json'},
              body:JSON.stringify({chat_id:message.chat.id,
                text:'တစ်ခုခု မှားသွားပါသည်။ တစ်မိနစ်ခန့်ကြာမှ ထပ်ကြိုးစားပါ။ / Something went wrong. Please try again in a minute.'}),
              signal:AbortSignal.timeout(8000)});
        } catch (_) { /* user can tap again */ }
      }
      return Response.json({error:'Please retry this update'}, {status:503});
    }
  };
}

// T2-3: my_chat_member updates can arrive out of order; only the newest
// update_id per bot+chat may change blocked/prefs state. Atomic via RPC
// (migration next_telegram); pre-migration / DB error fails open to the
// old behaviour rather than dropping a real block/unblock.
export async function claimChatMemberUpdate(env, fetcher, mode, chatId, updateId) {
  if (!env?.SUPABASE_URL || !env?.SUPABASE_SERVICE_ROLE_KEY ||
      !Number.isSafeInteger(updateId)) return true;
  try {
    const response = await fetcher(
      env.SUPABASE_URL.replace(/\/+$/, '') +
        '/rest/v1/rpc/claim_chat_member_update', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json',
          apikey: env.SUPABASE_SERVICE_ROLE_KEY,
          Authorization: 'Bearer ' + env.SUPABASE_SERVICE_ROLE_KEY },
        body: JSON.stringify({ p_bot: mode, p_chat_id: chatId,
          p_update_id: updateId }),
        signal: AbortSignal.timeout(8000),
      });
    if (!response.ok) { await response.body?.cancel().catch(() => {}); return true; }
    const body = (await readLimitedText(response, { limit: 4096 })).trim();
    return body !== 'false';
  } catch (_) { return true; }
}
