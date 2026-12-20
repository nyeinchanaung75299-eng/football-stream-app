import {socoCatalog} from './soco_catalog.mjs';
const KEY='soco-public-metadata-v1';
const MAX_AGE=25*60000;
// KV free tier: reads are the scarce operation when many viewers poll the
// soco catalogue. Cache the snapshot in-isolate for 60s (and misses for
// 30s) so viewer traffic does not translate into a KV get per request.
// Cron still checks the provider every 10 minutes; an unchanged catalogue
// does not need a KV put every run (B2-32), so the stored snapshot may be
// up to 25 minutes old while its contents were verified 10 minutes ago.
const READ_CACHE=new WeakMap();
async function boundedText(response,limit=6*1024*1024){
 const reader=response.body.getReader(),decoder=new TextDecoder();let size=0,text='';
 try{for(;;){const {done,value}=await reader.read();if(done)break;size+=value.byteLength;
  if(size>limit)throw Error('Catalog exceeds budget');text+=decoder.decode(value,{stream:true});}
  return text+decoder.decode();
 }finally{await reader.cancel().catch(()=>{});}
}
export async function readSocoSnapshot(env,{now=Date.now()}={}){
 if(!env.SOURCE_SNAPSHOTS)return null;
 const cached=READ_CACHE.get(env);
 if(cached&&now-cached.at<(cached.data?60000:30000))return cached.data;
 let data=null;
 try{
  const raw=await env.SOURCE_SNAPSHOTS.get(KEY,'json');
  const age=now-Date.parse(raw?.generated_at||'');
  if(raw?.ok===true&&Array.isArray(raw.matches)&&Number.isFinite(age)&&age>=0&&age<=MAX_AGE)data=raw;
 }catch{data=null;}
 // Keep the actual successful acquisition time; reads never make a snapshot newer.
 READ_CACHE.set(env,{at:now,data});
 return data;
}
const REFRESH_INFLIGHT=new WeakMap();
export function refreshSocoSnapshot(env,options={}){
 // Single-flight per env: overlapping cron/manual refreshes share one
 // provider fetch and one KV write instead of racing the budget counter.
 const existing=REFRESH_INFLIGHT.get(env);
 if(existing)return existing;
 const pending=refreshSocoSnapshotOnce(env,options)
  .finally(()=>{if(REFRESH_INFLIGHT.get(env)===pending)REFRESH_INFLIGHT.delete(env);});
 REFRESH_INFLIGHT.set(env,pending);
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
  const budgetKey='browser-budget-'+new Date(now).toISOString().slice(0,10);
  let spent=Number(await env.SOURCE_SNAPSHOTS.get(budgetKey))||0;
  // At most five minutes of measured browser wall time per day for this
  // publisher. Reserve before starting, including failures. No per-viewer scan.
  if(spent+6000>300000)return {ok:false,reason:'daily_browser_budget'};
  await env.SOURCE_SNAPSHOTS.put(budgetKey,String(spent+6000),{expirationTtl:172800});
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
  }catch{return {ok:false,reason:'browser_unavailable'};}
  finally{
   // The reservation already counted 6000ms. Only write again when the
   // measured time exceeded it, and then write max(reserved, actual) so
   // the counter can never move backwards (B2-32). The common case saves
   // one KV put per browser refresh.
   const actual=spent+Math.max(1000,Date.now()-started);
   if(actual>spent+6000)await env.SOURCE_SNAPSHOTS.put(budgetKey,String(actual),{expirationTtl:172800});
  }
 }
 // Only normalized public football metadata is stored. Failed refreshes retain
 // the previous timestamp; successful empty lists replace previous matches.
 try{
  const previous=await env.SOURCE_SNAPSHOTS.get(KEY,'json');
  const previousAge=now-Date.parse(previous?.generated_at||'');
  if(previous?.ok===true&&Array.isArray(previous.matches)&&
     Number.isFinite(previousAge)&&previousAge>=0&&previousAge<=12*60000&&
     JSON.stringify(previous.matches)===JSON.stringify(data.matches)){
   return {ok:true,results:data.matches.length,transport,generated_at:previous.generated_at,unchanged:true};
  }
 }catch{/* fall through to the put */}
 await env.SOURCE_SNAPSHOTS.put(KEY,JSON.stringify(data),{expirationTtl:3600});
 return {ok:true,results:data.matches.length,transport,generated_at:data.generated_at};
}
