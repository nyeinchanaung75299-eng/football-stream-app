import {socoCatalog} from './soco_catalog.mjs';
const KEY='soco-public-metadata-v1';
const MAX_AGE=55*60000; // B3-07 unchanged-skip window below
// KV free tier: reads are the scarce operation when many viewers poll the
// soco catalogue. Cache the snapshot in-isolate for 60s (and misses for
// 30s) so viewer traffic does not translate into a KV get per request.
// Cron checks the provider every 15 minutes (B3-07, was 10); an
// unchanged catalogue does not need a KV put every run (B2-32). The
// unchanged/volatile skip window is 30 minutes so a put always lands
// by age 45, before the 55-minute read MAX_AGE: with a 45-minute skip
// the snapshot went unreadable at 55 while the next put only arrived
// at 60, a 5-minute null window every hour that pushed viewers onto
// the live fallback. Worst case puts: 96/day changed-every-run
// (was 144), ~32/day unchanged, plus browser-budget puts only on the
// browser fallback path (budget puts flush every 30s of browser
// time, so at most ~20/day instead of one per attempt).
// B3-55: module-level bounded cache (env identity is not guaranteed
// stable per request); keyed by nothing sensitive, TTL-checked on read.
let READ_CACHE=null;
const ENV_IDS=new WeakMap();let NEXT_ENV_ID=1;
function envId(env){let id=ENV_IDS.get(env.SOURCE_SNAPSHOTS);if(!id){id=NEXT_ENV_ID++;ENV_IDS.set(env.SOURCE_SNAPSHOTS,id);}return id;}
async function boundedText(response,limit=6*1024*1024){
 const reader=response.body.getReader(),decoder=new TextDecoder();let size=0,text='';
 try{for(;;){const {done,value}=await reader.read();if(done)break;size+=value.byteLength;
  if(size>limit)throw Error('Catalog exceeds budget');text+=decoder.decode(value,{stream:true});}
  return text+decoder.decode();
 }finally{await reader.cancel().catch(()=>{});}
}
export async function readSocoSnapshot(env,{now=Date.now()}={}){
 if(!env.SOURCE_SNAPSHOTS)return null;
 const cached=READ_CACHE;
 if(cached&&cached.envId===envId(env)&&now-cached.at<(cached.data?60000:30000))return cached.data;
 let data=null;
 try{
  const raw=await env.SOURCE_SNAPSHOTS.get(KEY,'json');
  const age=now-Date.parse(raw?.generated_at||'');
  if(raw?.ok===true&&Array.isArray(raw.matches)&&Number.isFinite(age)&&age>=0&&age<=MAX_AGE)data=raw;
 }catch{data=null;}
 // Keep the actual successful acquisition time; reads never make a snapshot newer.
 READ_CACHE={at:now,data,envId:envId(env)};
 return data;
}
let REFRESH_INFLIGHT=null; let BROWSER_BACKOFF={failures:0,nextAt:0};
// B3-07: browser-budget charges accumulate in-isolate and flush to KV
// only every 30s of measured browser time (was one put per attempt:
// HTTP-down/browser-up all day cost 96 budget puts + 96 snapshot puts).
// An isolate eviction loses <30s of accounting, the same order as the
// existing in-isolate backoff; the daily cap check includes pending.
let BROWSER_BUDGET_PENDING=null;
export function refreshSocoSnapshot(env,options={}){
 // Single-flight per env: overlapping cron/manual refreshes share one
 // provider fetch and one KV write instead of racing the budget counter.
 if(REFRESH_INFLIGHT)return REFRESH_INFLIGHT;
 const pending=refreshSocoSnapshotOnce(env,options)
  .finally(()=>{if(REFRESH_INFLIGHT===pending)REFRESH_INFLIGHT=null;});
 REFRESH_INFLIGHT=pending;
 return pending;
}
async function refreshSocoSnapshotOnce(env,{fetcher=fetch,now=Date.now()}={}){
 if(!env.SOURCE_SNAPSHOTS)return {ok:false,reason:'storage_missing'};
 let data,transport='http',browserBudgetPuts=0;
 try{
  const response=await fetcher('https://json.vnres.co/matches.json',{
   headers:{Accept:'application/javascript,application/json','User-Agent':'Mozilla/5.0'},
   redirect:'manual',signal:AbortSignal.timeout(6000),
  });
  if(!response.ok){await response.body?.cancel();throw Error('Catalog unavailable');}
  data=socoCatalog(await boundedText(response),{now});
 }catch{
  if(!env.BROWSER)return {ok:false,reason:'browser_missing'};
  // B3-07: exponential backoff after repeated HTTP+browser failure so a
  // dead provider cannot burn a KV budget put every 10-minute cron tick.
  if(now<BROWSER_BACKOFF.nextAt)return {ok:false,reason:'browser_backoff',kv_puts:0};
  const budgetKey='browser-budget-'+new Date(now).toISOString().slice(0,10);
  let spent=Number(await env.SOURCE_SNAPSHOTS.get(budgetKey))||0;
  const pendingMs=BROWSER_BUDGET_PENDING?.envId===envId(env)&&
   BROWSER_BUDGET_PENDING.budgetKey===budgetKey
   ?BROWSER_BUDGET_PENDING.ms:0;
  // At most five minutes of measured browser wall time per day for this
  // publisher. Reserve before starting, including failures. No per-viewer scan.
  if(spent+pendingMs+6000>300000)return {ok:false,reason:'daily_browser_budget',kv_puts:0};
  const started=Date.now();
  let budgetPuts=0, browserFailure=null;
  try{
   transport='browser';
   const response=await env.BROWSER.quickAction('content',{
    url:'https://json.vnres.co/matches.json',
    gotoOptions:{waitUntil:'domcontentloaded',timeout:2500},actionTimeout:2000,
    rejectResourceTypes:['image','media','font','stylesheet'],setJavaScriptEnabled:false,
   });
   if(!response.ok){await response.body?.cancel();browserFailure='browser_http_'+response.status;}
   else{
    const payload=JSON.parse(await boundedText(response));
    if(payload.success!==true||typeof payload.result!=='string')browserFailure='browser_response';
    else{
     const pre=payload.result.match(/<pre\b[^>]*>([\s\S]*?)<\/pre>/i)?.[1];
     if(!pre)browserFailure='browser_catalog_missing';
     else{
      const text=pre.replace(/&lt;/g,'<').replace(/&gt;/g,'>').replace(/&quot;/g,'"').replace(/&#39;/g,"'").replace(/&amp;/g,'&');
      data=socoCatalog(text,{now});
     }
    }
   }
  }catch{
   BROWSER_BACKOFF.failures+=1;
   BROWSER_BACKOFF.nextAt=now+Math.min(3600000,600000*2**Math.min(3,BROWSER_BACKOFF.failures-1));
   browserFailure='browser_unavailable';
  }
  // B3-07: flush the budget to KV only once 30s has accumulated (count
  // at least the 6s reservation per attempt); below that it stays in
  // BROWSER_BUDGET_PENDING and costs no put.
  const accumulated=pendingMs+Math.max(6000,Date.now()-started);
  if(accumulated>=30000){
   // B-37/B2-28: KV budget is a soft cap (read-modify-write, no extra
   // puts); on put failure keep the pending accounting instead of
   // losing it, so the cap is not silently exceeded. Re-read right
   // before the flush (one extra KV read on the rare flush path, no
   // extra write) and never write back less than a concurrent
   // isolate already recorded, so its charge is not lost.
   try{
    const fresh=Number(await env.SOURCE_SNAPSHOTS.get(budgetKey))||0;
    await env.SOURCE_SNAPSHOTS.put(budgetKey,
     String(Math.max(spent,fresh)+accumulated),
     {expirationTtl:172800});
    budgetPuts=1;BROWSER_BUDGET_PENDING=null;
   }catch(error){
    console.error(JSON.stringify({event:'soco_browser_budget_put_failed',
     category:error?.name||'Error'}));
    BROWSER_BUDGET_PENDING={envId:envId(env),budgetKey,ms:accumulated};
   }
  }else{
   BROWSER_BUDGET_PENDING={envId:envId(env),budgetKey,ms:accumulated};
  }
  if(browserFailure)return {ok:false,reason:browserFailure,kv_puts:budgetPuts};
  browserBudgetPuts=budgetPuts;
 }
 BROWSER_BACKOFF={failures:0,nextAt:0};
 // Only normalized public football metadata is stored. Failed refreshes retain
 // the previous timestamp; successful empty lists replace previous matches.
 try{
  const previous=await env.SOURCE_SNAPSHOTS.get(KEY,'json');
  const previousAge=now-Date.parse(previous?.generated_at||'');
  if(previous?.ok===true&&Array.isArray(previous.matches)&&
     Number.isFinite(previousAge)&&previousAge>=0){
   const unchanged=JSON.stringify(previous.matches)===JSON.stringify(data.matches);
   // B3-07: volatile-only churn (live status/hot flag flips with the
   // same match set) is deferred up to 30 minutes instead of paying a
   // KV put every cron tick; added/removed matches always put at once.
   const material=(rows)=>JSON.stringify(rows.map(row=>[
     row.source_id,row.match_time,row.home_team,row.away_team,
     (row.anchors||[]).map(a=>a.room_num).join(',')]));
   const volatileOnly=!unchanged&&
     material(previous.matches)===material(data.matches);
   if((unchanged||volatileOnly)&&previousAge<=30*60000){
    return {ok:true,results:data.matches.length,transport,generated_at:previous.generated_at,unchanged:true,kv_puts:transport==='browser'?browserBudgetPuts:0};
   }
  }
 }catch(error){
  // A KV read failure here costs an extra put; log it (quota-relevant)
  // instead of silently falling through every cron tick.
  console.error(JSON.stringify({event:'soco_snapshot_previous_read_failed',
   category:error?.name||'Error'}));
 }
 await env.SOURCE_SNAPSHOTS.put(KEY,JSON.stringify(data),{expirationTtl:5400});
 return {ok:true,results:data.matches.length,transport,generated_at:data.generated_at,kv_puts:transport==='browser'?browserBudgetPuts+1:1};
}
