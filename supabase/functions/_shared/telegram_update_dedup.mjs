// Lease Telegram update IDs durably across independent Edge Function instances.
import { readLimitedJson, readLimitedText } from './limited_body.mjs';
import { sameSecret } from './secret_compare.mjs';
export function withTelegramUpdateDedup(handler, {mode, env, fetcher = fetch}) {
  return async (req) => {
    const prefix = mode === 'viewer' ? 'TG_VIEWER' : 'TG_ADMIN';
    if (req.method !== 'POST' || !env.SUPABASE_URL || !env.SUPABASE_SERVICE_ROLE_KEY ||
        !env[prefix+'_BOT_TOKEN'] || !env[prefix+'_WEBHOOK_SECRET'] ||
        !(await sameSecret(req.headers.get('X-Telegram-Bot-Api-Secret-Token'),
          env[prefix+'_WEBHOOK_SECRET']))) {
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
    const command = raw.split(/\s+/)[0].split('@')[0].toLowerCase();
    // These Admin menus and diagnostics do not access the update store.
    if (mode === 'admin' && [
      '/start', '/menu', '/help', '/tools', '/apk', '/downloads', '/build',
      '/whoami', '/testbot', '/security',
    ].includes(command)) return handler(req);

    // A read can still be attempted when the dedup store fails before any
    // handler runs. Allow a repeated reply without retrying a mutation.
    const readOnlyAdmin = mode === 'admin' && (
      ['/channels', '/categories', '/bein', '/search', '/health', '/status',
        '/matches', '/schedule', '/reports'].includes(command) ||
      /^(?:(?:all|cats|bein):\d{1,4}|cat:\d{1,4}:\d{1,4}|search:[A-Za-z0-9_-]{1,43}:\d{1,4}|channel:[0-9a-f-]{36})$/.test(raw)
    );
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
      await run(path,'PATCH',{completed:true});
      return response;
    } catch (_) {
      if (!claimed && readOnlyAdmin) return handler(req);
      // B2-27: never delete a claimed update on handler failure. The claim
      // lease expires for retry; deleting it let a Telegram retry repeat a
      // partially-applied mutation immediately.
      return Response.json({error:'Please retry this update'}, {status:503});
    }
  };
}
