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

const MUTATIONS = {
  viewer: new Set(['/apk', '/download', '/unsubscribe', '/forgetme']),
  admin: new Set([
    '/apk_viewer', '/apk_admin', '/backup_source', '/project_backup',
    '/subscribe', '/unsubscribe', '/alerts', '/monitor', '/football',
    '/confirmmap', '/confirmunmap',
  ]),
};
const EXPENSIVE_READS = {
  viewer: new Set(['/build']),
  admin: new Set(['/build', '/testbot', '/highlights']),
};
const MUTATION_CALLBACK = {
  viewer: /^(?:remind|cancel|broken):[0-9a-f-]{36}$/i,
  admin: /^(?:manageon|manageoff):[0-9a-f-]{36}(?::\d{1,12})?$/i,
};
const EXPENSIVE_CALLBACK = {
  viewer: null,
  admin: /^hl:\d{1,3}$/,
};

export function telegramUpdateNeedsDedup(mode, raw) {
  const command = String(raw || '').trim().split(/\s+/)[0].split('@')[0].toLowerCase();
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
       (env[prefix+'_WEBHOOK_SECRET_PREV'] &&
        await sameSecret(provided, env[prefix+'_WEBHOOK_SECRET_PREV'])));
    if (req.method !== 'POST' || !env.SUPABASE_URL || !env.SUPABASE_SERVICE_ROLE_KEY ||
        !env[prefix+'_BOT_TOKEN'] || !secretOk) {
      return handler(req);
    }
    const update = await readLimitedJson(req.clone(), { limit: 262144, fallback: null });
    if (!Number.isSafeInteger(update?.update_id) || update.update_id < 0) return handler(req);
    const message = update.callback_query?.message || update.message;
    const from = update.callback_query?.from || update.message?.from;
    if (!message?.chat || !from) return handler(req);
    // Keep pairing and unauthorized commands free of database access.
    if (mode === 'admin' && (message.chat.type !== 'private' ||
        String(message.chat.id) !== String(from.id) ||
        !(env.TG_ADMIN_USER_IDS||'').split(',').map(x=>x.trim()).includes(String(from.id)))) {
      return handler(req);
    }
    const raw = String(update.callback_query?.data ?? update.message?.text ?? '').trim();
    const kind = telegramUpdateNeedsDedup(mode, raw);
    if (!kind) return handler(req);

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
        await run(path,'PATCH',{completed:true});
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
      // B2-27/T3: never delete a claimed update on handler failure. The
      // claim lease expires for retry; deleting it let a Telegram retry
      // repeat a partially-applied mutation immediately.
      return Response.json({error:'Please retry this update'}, {status:503});
    }
  };
}
