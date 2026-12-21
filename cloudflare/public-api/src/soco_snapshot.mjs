import {socoCatalog} from './soco_catalog.mjs';
const KEY='soco-public-metadata-v1';
const MAX_AGE=40*60000; // B3-07 unchanged-skip window below
// KV free tier: reads are the scarce operation when many viewers poll the
// soco catalogue. Cache the snapshot in-isolate for 60s (and misses for
// 30s) so viewer traffic does not translate into a KV get per request.
// Cron still checks the provider every 10 minutes; an unchanged catalogue
// does not need a KV put every run (B2-32), so the stored snapshot may be
// up to 25 minutes old while its contents were verified 10 minutes ago.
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
 let data,transport='http';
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
  // At most five minutes of measured browser wall time per day for this
  // publisher. Reserve before starting, including failures. No per-viewer scan.
  if(spent+6000>300000)return {ok:false,reason:'daily_browser_budget',kv_puts:0};
  const started=Date.now();
  try{
   transport='browser';
   const response=await env.BROWSER.quickAction('content',{
    url:'https://json.vnres.co/matches.json',
    gotoOptions:{waitUntil:'domcontentloaded',timeout:2500},actionTimeout:2000,
    rejectResourceTypes:['image','media','font','stylesheet'],setJavaScriptEnabled:false,
   });
   if(!response.ok){await response.body?.cancel();return {ok:false,reason:'browser_http_'+response.status};}
   const payload=JSON.parse(await boundedText(response));
   if(payload.success!==true||typeof payload.result!=='string')return {ok:false,reason:'browser_response'};
   const pre=payload.result.match(/<pre\b[^>]*>([\s\S]*?)<\/pre>/i)?.[1];
   if(!pre)return {ok:false,reason:'browser_catalog_missing'};
   const text=pre.replace(/&lt;/g,'<').replace(/&gt;/g,'>').replace(/&quot;/g,'"').replace(/&#39;/g,"'").replace(/&amp;/g,'&');
   data=socoCatalog(text,{now});
  }catch{
   BROWSER_BACKOFF.failures+=1;
   BROWSER_BACKOFF.nextAt=now+Math.min(3600000,600000*2**Math.min(3,BROWSER_BACKOFF.failures-1));
   return {ok:false,reason:'browser_unavailable',kv_puts:1};
  }
  finally{
   // B3-07: exactly one budget put per browser attempt (was reserve +
   // possible second put). Count at least the 6s reservation.
   const actual=spent+Math.max(6000,Date.now()-started);
   await env.SOURCE_SNAPSHOTS.put(budgetKey,String(actual),{expirationTtl:172800})
    .catch(()=>{});
  }
 }
 BROWSER_BACKOFF={failures:0,nextAt:0};
 // Only normalized public football metadata is stored. Failed refreshes retain
 // the previous timestamp; successful empty lists replace previous matches.
 try{
  const previous=await env.SOURCE_SNAPSHOTS.get(KEY,'json');
  const previousAge=now-Date.parse(previous?.generated_at||'');
  if(previous?.ok===true&&Array.isArray(previous.matches)&&
     Number.isFinite(previousAge)&&previousAge>=0&&previousAge<=25*60000&&
     JSON.stringify(previous.matches)===JSON.stringify(data.matches)){
   return {ok:true,results:data.matches.length,transport,generated_at:previous.generated_at,unchanged:true,kv_puts:transport==='browser'?1:0};
  }
 }catch{/* fall through to the put */}
 await env.SOURCE_SNAPSHOTS.put(KEY,JSON.stringify(data),{expirationTtl:3600});
 return {ok:true,results:data.matches.length,transport,generated_at:data.generated_at,kv_puts:transport==='browser'?2:1};
}
