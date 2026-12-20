import { sameSecretDigest, secretAttemptAllowed, noteSecretFailure } from './secret_compare.mjs';
import { readLimitedBytes, readLimitedJson } from './limited_body.mjs';
import { telegramApiFetch } from './telegram_api.mjs';
import { safeText } from './telegram_text.mjs';
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const clean = value => safeText(value, 90);
// T30: viewer strings in English/Myanmar, chosen from Telegram language_code.
const STRINGS = {
  en: {
    unsubscribed: 'All your match reminders are cancelled.',
    forgotten: 'Your reminders and line reports stored by this bot have been deleted.',
    cap: 'You have 50 reminders. Cancel an old reminder in /reminders first.',
    globalCap: 'Reminders are temporarily full. Please try again later.',
    blocked: 'This chat cannot use reminders or reports right now.',
    reportCap: 'You have sent 10 reports this hour. Please try again later.',
    reportGlobalCap: 'Reports are temporarily full. Please try again later.',
    tryLater: 'Temporarily unavailable. Please try again later.',
  },
  my: {
    unsubscribed: 'သင်၏ ပွဲသတိပေးချက်အားလုံး ပယ်ဖျက်ပြီးပါပြီ။',
    forgotten: 'ဤ bot တွင် သိမ်းထားသော သင်၏ သတိပေးချက်နှင့် report များ ဖျက်ပြီးပါပြီ။',
    cap: 'သတိပေးချက် ၅၀ ခု ပြည့်နေပါပြီ။ /reminders တွင် အဟောင်းတစ်ခု အရင် ပယ်ဖျက်ပါ။',
    globalCap: 'သတိပေးချက်များ ခေတ္တပြည့်နေပါပြီ။ နောက်မှ ထပ်ကြိုးစားပါ။',
    blocked: 'ဤ chat သည် ယခု သတိပေးချက်/report သုံး၍မရပါ။',
    reportCap: 'ဤနာရီအတွင်း report ၁၀ ခု ပို့ပြီးပါပြီ။ နောက်မှ ထပ်ကြိုးစားပါ။',
    reportGlobalCap: 'Report များ ခေတ္တပြည့်နေပါပြီ။ နောက်မှ ထပ်ကြိုးစားပါ။',
    tryLater: 'ခေတ္တ မရနိုင်ပါ။ နောက်မှ ထပ်ကြိုးစားပါ။',
  },
};
export const viewerStrings = lang => STRINGS[lang === 'my' ? 'my' : 'en'];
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
  async function handle(raw, chatId, lang = 'en') {
    const t = viewerStrings(lang);
    if (raw==='/forgetme') {
      // T26: delete-my-data for everything this bot stores per chat.
      await db('nca_viewer_reminders?chat_id=eq.'+chatId,'DELETE');
      await db('nca_viewer_reports?chat_id=eq.'+chatId,'DELETE');
      return {text:t.forgotten};
    }
    if (raw==='/reminders' || raw==='/unsubscribe') {
      if (raw==='/unsubscribe') {
        await db('nca_viewer_reminders?chat_id=eq.'+chatId,'DELETE');
        return {text:t.unsubscribed};
      }
      const rows=await db('nca_viewer_reminders?select=match_id,due_at&chat_id=eq.'+chatId+
        '&delivered_at=is.null&order=due_at.asc&limit=50');
      return {text:rows.length+' active reminders. Choose a match in /today or /schedule to add one.\n/unsubscribe cancels all reminders.',
        keyboard:{inline_keyboard:rows.map(r=>[{text:'Cancel '+new Date(r.due_at).toLocaleString('en-GB',{timeZone:'Asia/Yangon'}),
          callback_data:'cancel:'+r.match_id}])}};
    }
    const action=raw.match(/^(remind|cancel|report|broken):(.+)$/);
    if (!action || !UUID.test(action[2])) return null;
    const [,kind,id]=action;
    if (kind==='remind' || kind==='cancel') {
      if (kind==='cancel') {
        await db('nca_viewer_reminders?chat_id=eq.'+chatId+'&match_id=eq.'+id,'DELETE');
        return {text:'Reminder cancelled.'};
      }
      const fixture=await match(id);
      const kickoff=new Date(fixture?.kickoff_at).valueOf();
      if (!fixture || !Number.isFinite(kickoff) || kickoff<=clock().valueOf())
        return {text:'This match has started or is no longer available.'};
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
      const soon = kickoff - clock().valueOf() <= 10*60000;
      return {text:'🔔 Reminder set for '+clean(fixture.home_team)+' vs '+clean(fixture.away_team)+
        (soon ? '. Kickoff is near, so it will arrive on the next pulse (within ~2 minutes).'
              : '. We will send it about 10 minutes before kickoff.')+
        '\n/reminders to manage; /unsubscribe to stop all.',
        keyboard:{inline_keyboard:[[{text:'Open match',url:site+'?match='+id},{text:'Cancel reminder',callback_data:'cancel:'+id}]]}};
    }
    if (kind==='report') {
      const channels=await db('channels?select=id,name&id=eq.'+id+'&is_active=eq.true&limit=1');
      if (!channels.length) return {text:'Channel is no longer available.'};
      const lines=await db('channel_lines?select=id,label&channel_id=eq.'+id+'&is_active=eq.true&order=sort_order&limit=20');
      return {text:'Report a broken line for '+clean(channels[0].name)+'. Select the line that failed:',
        keyboard:{inline_keyboard:lines.map((l,i)=>[{text:clean(l.label)||'Line '+(i+1),callback_data:'broken:'+l.id}])}};
    }
    const lines=await db('channel_lines?select=id,channel_id,label&id=eq.'+id+'&is_active=eq.true&limit=1');
    const line=lines[0];
    if (!line) return {text:'This line is no longer available.'};
    const channels=await db('channels?select=id,name&id=eq.'+line.channel_id+'&is_active=eq.true&limit=1');
    if (!channels.length) return {text:'This channel is no longer available.'};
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
    if (outcome==='cap') return {text:t.reportCap};
    if (outcome==='global_cap') return {text:t.reportGlobalCap};
    if (outcome==='blocked') return {text:t.blocked};
    if (outcome===null) {
      const recent=await db('nca_viewer_reports?select=id&chat_id=eq.'+chatId+'&created_at=gte.'+
        new Date(clock().valueOf()-3600000).toISOString()+'&limit=10');
      if (recent.length>=10) return {text:t.reportCap};
      await db('nca_viewer_reports?on_conflict=chat_id,line_id,report_day','POST',{
        chat_id:chatId,channel_id:line.channel_id,line_id:id,
      },'resolution=ignore-duplicates,return=representation');
    }
    return {text:'Report saved: '+clean(channels[0].name)+' • '+clean(line.label)+'. Thank you.'};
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
      const stored=await db('nca_viewer_scheduler?select=secret_sha256&id=eq.1');
      schedulerHashCache={at:Date.now(),hash:stored[0]?.secret_sha256||null};
    }
    if (!schedulerHashCache.hash || !(await sameSecretDigest(key, schedulerHashCache.hash))) {
      noteSecretFailure('viewer-pulse', req);
      return Response.json({error:'Unauthorized'}, {status:401});
    }
    if (!env.TG_VIEWER_BOT_TOKEN) return Response.json({error:'Bot not configured'}, {status:503});
    const now=clock();
    const dueQuery='nca_viewer_reminders?select=chat_id,match_id&delivered_at=is.null&due_at=lte.'+
      now.toISOString()+'&or=(retry_after.is.null,retry_after.lt.'+now.toISOString()+')&order=due_at.asc&limit=20';
    let rows;
    try { rows=await db(dueQuery+'&blocked_at=is.null'); }
    catch (_) { rows=await db(dueQuery); } // pre-migration column absent
    let delivered=0;
    const started=performance.now();
    const queue=[...rows];
    const workers=Array.from({length:Math.min(4,queue.length)},async()=>{
    while(queue.length){
      const r=queue.shift();
      if (performance.now()-started>35000) return;
      const path='nca_viewer_reminders?chat_id=eq.'+r.chat_id+'&match_id=eq.'+r.match_id;
      // Claim a short delivery lease so overlapping scheduler calls cannot send twice.
      const claim=await db(path+'&delivered_at=is.null&or=(retry_after.is.null,retry_after.lt.'+now.toISOString()+')','PATCH',
        {retry_after:new Date(now.valueOf()+2*60000).toISOString()});
      if (!claim.length) continue;
      try {
        const fixture=await match(r.match_id);
        if (!fixture || new Date(fixture.kickoff_at).valueOf()<now.valueOf()-5*60000) {
          await db(path,'DELETE'); continue;
        }
        if (new Date(fixture.kickoff_at).valueOf()>now.valueOf()+10*60000) {
          await db(path,'PATCH',{due_at:new Date(new Date(fixture.kickoff_at).valueOf()-10*60000).toISOString(),retry_after:null});
          continue;
        }
        const result=await telegramApiFetch(fetcher,env.TG_VIEWER_BOT_TOKEN,'sendMessage',{
          method:'POST',headers:{'Content-Type':'application/json'},signal:AbortSignal.timeout(8000),
          body:JSON.stringify({chat_id:r.chat_id,text:'🔔 '+clean(fixture.home_team)+' vs '+clean(fixture.away_team)+
            '\n'+new Date(fixture.kickoff_at).toLocaleString('en-GB',{timeZone:'Asia/Yangon'})+' MMT',
            reply_markup:{inline_keyboard:[[{text:'Watch match',url:site+'?match='+r.match_id}]]}}),
        });
        const json=await readLimitedJson(result,{limit:262144,fallback:null});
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
      } catch (_) { /* Lease permits a bounded retry on a later pulse. */ }
    }
    });
    await Promise.all(workers);
    console.log(JSON.stringify({event:'viewer_reminder_pulse',due:rows.length,delivered}));
    return Response.json({ok:true,delivered});
  }
  return {handle,pulse};
}
