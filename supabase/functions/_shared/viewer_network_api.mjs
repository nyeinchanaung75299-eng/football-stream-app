// A fixed public API fallback on an independent network. No database/service
// credentials, Admin/Auth/REST routes, arbitrary upstreams, or media relay.
const PUBLIC_ORIGIN = 'https://football-api.nyeinchanaung.us.ci';
const CORS = {'Access-Control-Allow-Origin':'*','Access-Control-Allow-Methods':'GET,HEAD,POST,OPTIONS',
 'Access-Control-Allow-Headers':'apikey,content-type,cache-control','X-Content-Type-Options':'nosniff'};
const UUID='[0-9a-fA-F-]{36}';
const SOURCE='(?:soco|yyzb|cola|fawa|arena|repository)';
function route(path, method) {
 if (['GET','HEAD'].includes(method)) {
  if (['/matches','/channels','/tv-schedule','/app-config'].includes(path))return {ttl:path==='/matches'||path==='/channels'?15:30,image:false};
  if (path==='/highlights')return {ttl:30,image:false}; // B-26 parity
  if (/^\/team-logos\/\d{1,12}$/.test(path)||new RegExp('^/channel-logos/'+UUID+'$').test(path))return {ttl:3600,image:true};
  if (new RegExp('^/sources/'+SOURCE+'/matches$').test(path))return {ttl:15,image:false};
  // B-26: combat match ids are 28 hex chars, not UUIDs.
  if (new RegExp('^/(?:matches|channels)/(?:'+UUID+'|[0-9a-fA-F]{28})/streams$').test(path))return {ttl:0,image:false};
 }
 if (method==='POST'&&new RegExp('^/sources/'+SOURCE+'/streams$').test(path))return {ttl:0,image:false};
 if (method==='POST'&&path==='/reports')return {ttl:0,image:false}; // B-26
 return null;
}
async function readBounded(body, limit) {
 const reader=body?.getReader();if(!reader)return new Uint8Array();
 const chunks=[];let size=0;
 try {for(;;){const {done,value}=await reader.read();if(done)break;size+=value.byteLength;
  if(size>limit)throw Error('Response budget exceeded');chunks.push(value);}}
 finally {await reader.cancel().catch(()=>{});}
 const bytes=new Uint8Array(size);let offset=0;
 for(const chunk of chunks){bytes.set(chunk,offset);offset+=chunk.length;}return bytes;
}
/** @param {{ apiKey?: string, fetcher?: typeof fetch, now?: () => number }} [options] */
export function createViewerNetworkApi({apiKey,fetcher=globalThis.fetch,now=Date.now}={}) {
 // Ops status in code (checklist #75): a missing VIEWER_PUBLIC_API_KEY
 // Edge secret is a server misconfiguration, not a client auth
 // failure. Say so (503 + stable code, never the value) so health
 // checks and logs distinguish it from a wrong presented key.
 if(!apiKey)console.error(JSON.stringify(
  {event:'viewer_public_api_key_missing',service:'viewer-network-api'}));
 const cache=new Map(),limits=new Map(),inflight=new Map();let cachedBytes=0;
 const json=(body,status)=>Response.json(body,{status,headers:{...CORS,'Cache-Control':'no-store'}});
 return async function handle(request) {
  const incoming=new URL(request.url);
  if(request.method==='OPTIONS')return new Response(null,{status:204,headers:CORS});
  const path=incoming.pathname.replace(/^\/(?:functions\/v1\/)?viewer-network-api(?=\/|$)/,'')||'/';
  if(!apiKey)return json({error:'Public API is not configured.',
   code:'viewer_public_api_key_missing'},503);
  // The key is the existing public publishable key, never a user/service
  // JWT. Header-only, except image routes where <img> cannot set headers.
  const imageRoute=/^\/(?:team-logos\/\d{1,12}|channel-logos\/[0-9a-fA-F-]{36})$/.test(path);
  const presentedKey=request.headers.get('apikey')||
    (imageRoute?incoming.searchParams.get('apikey'):null);
  // Constant-time compare (lengths first).
  let keyDiff = !apiKey || !presentedKey || presentedKey.length !== apiKey.length ? 1 : 0;
  if (!keyDiff) for (let i = 0; i < apiKey.length; i++) keyDiff |= presentedKey.charCodeAt(i) ^ apiKey.charCodeAt(i);
  if(keyDiff)
   return json({error:'Public API key required.'},401);
  if(path==='/health'&&request.method==='GET')return json({ok:true,service:'viewer-network-api'},200);
  const spec=route(path,request.method);if(!spec)return json({error:'Route not available.'},404);
  const upstream=new URL(path,PUBLIC_ORIGIN);
  // B3-26 per-route param allowlist + value validation for cache key.
  const allowed=spec.image?[]
   :path==='/tv-schedule'?['date','days','fresh']
   :path==='/highlights'?['action','offset','query','entry_id']
   :path.startsWith('/sources/')&&path.endsWith('/matches')?['date','limit','offset','fresh']
   :['fresh'];
  for(const name of allowed){
   const value=incoming.searchParams.get(name); if(value===null)continue;
   if(name==='date'&&!/^\d{4}-\d{2}-\d{2}$/.test(value))continue;
   if(name==='days'&&!['1','3','7','8'].includes(value))continue;
   if(name==='fresh'&&value!=='1')continue;
   if(name==='action'&&!['catalog','details'].includes(value))continue;
   if(name==='query'&&value.length>80)continue;
   if(name==='entry_id'&&value.length>128)continue;
   if(['limit','offset'].includes(name)&&(!/^\d{1,5}$/.test(value)||Number(value)>15000))continue;
   upstream.searchParams.set(name,value);
  }
  const fresh=incoming.searchParams.get('fresh')==='1'||/(?:^|,)\s*no-cache\b/i.test(request.headers.get('Cache-Control')||'');
  const cacheUrl=new URL(upstream);cacheUrl.searchParams.delete('fresh');
  // B2-35: normalize parameter order so equivalent catalogues share one
  // cache entry / single-flight fill instead of one per ordering.
  const sorted=[...cacheUrl.searchParams.entries()].sort((a,b)=>a[0].localeCompare(b[0]));
  cacheUrl.search='';for(const [name,value] of sorted)cacheUrl.searchParams.append(name,value);
  const cacheKey=cacheUrl.href;
  const reply=(entry)=>new Response(request.method==='HEAD'?null:entry.bytes,{status:200,headers:{...CORS,'Content-Type':entry.type,
   'Cache-Control':spec.ttl&&!fresh?`public, max-age=${spec.ttl}`:'no-store'}});
  const hit=cache.get(cacheKey);
  if(!fresh&&spec.ttl&&hit&&hit.until>now())return reply(hit);
  const negative=cache.get('neg:'+cacheKey);
  if(negative&&negative.until>now())return json({error:'Public source temporarily unavailable.'},502);
  // B2-35: platform-set identity only; x-forwarded-for is spoofable on a
  // direct function call and would let callers rotate limiter buckets.
  const ip=(request.headers.get('cf-connecting-ip')||request.headers.get('x-real-ip')||'anonymous').trim().slice(0,100);
  let budget=limits.get(ip);if(!budget||budget.until<=now())budget={count:0,until:now()+60000};
  limits.set(ip,budget);if(++budget.count>180)return json({error:'Please retry shortly.'},429);
  // fresh=1 bypasses caches, so it gets its own much smaller budget.
  if(fresh){
   const freshKey='fresh:'+ip;let freshBudget=limits.get(freshKey);
   if(!freshBudget||freshBudget.until<=now())freshBudget={count:0,until:now()+60000};
   limits.set(freshKey,freshBudget);
   if(++freshBudget.count>12)return json({error:'Please retry shortly.'},429);
  }
  // B-26: hard cap + sweep for the limits map.
  if(limits.size>1000){let scanned=0;for(const [key,value] of limits){if(value.until<=now())limits.delete(key);if(++scanned>=512)break;}
   while(limits.size>4096)limits.delete(limits.keys().next().value);}
  // B3-26 joiners counted above before awaiting the shared fill.
  const pending=inflight.get(cacheKey);
  // B-26: a fresh request never joins a non-fresh in-flight fill.
  if(pending&&spec.ttl&&!fresh){try{return reply(await pending);}catch(_){/* fall through to own fill */}}
  const controller=new AbortController();const timer=setTimeout(()=>controller.abort(),spec.image?8000:15000);
  const fill=(async()=>{
  try {
   const headers={Accept:spec.image?'image/png,image/jpeg,image/webp':'application/json'};
   let body;
   if(request.method==='POST'){
    const bytes=await readBounded(request.body,16384);body=new TextDecoder().decode(bytes);
    JSON.parse(body);headers['Content-Type']='application/json';
   }
   if(fresh)headers['Cache-Control']='no-cache';
   let response=await fetcher(upstream.href,{method:request.method,headers,body, // B3-26 HEAD stays HEAD
    redirect:'manual',signal:controller.signal});
   if(!response.ok&&path==='/sources/soco/matches'&&request.method!=='POST'){
    await response.body?.cancel();
    // Recover only the one fixed public Soco feed. Never accept a caller URL
    // or publish raw JSONP/provider fields in the catalog response.
    const catalog=await fetcher('https://json.vnres.co/matches.json',{
      headers:{Accept:'application/javascript,application/json','User-Agent':'Mozilla/5.0',Origin:'https://m.sutbongtv.com',Referer:'https://m.sutbongtv.com/'},
      redirect:'manual',signal:controller.signal,
    });
    if(catalog.ok){
      const {socoCatalog}=await import('./soco_catalog.mjs');
      const raw=await readBounded(catalog.body,6*1024*1024);
      response=Response.json(socoCatalog(new TextDecoder().decode(raw),{now:now()}));
    }else{
      await catalog.body?.cancel();
      // A provider may reject this server network. Reuse a recent verified
      // public snapshot; an outage/error file must never become empty success.
      const base='https://raw.githubusercontent.com/nyeinchanaung75299-eng/football-stream-app/feed/public/';
      const options={headers:{Accept:'application/json'},redirect:'manual',signal:controller.signal};
      const stamp=await fetcher(base+'source-status.json?t='+Math.floor(now()/60000),options);
      if(!stamp.ok){await stamp.body?.cancel();throw Error('Snapshot status unavailable');}
      const health=JSON.parse(new TextDecoder().decode(await readBounded(stamp.body,32768)));
      const updated=health?.sources?.soco?.last_successful_update_at;
      const age=now()-Date.parse(updated||'');
      if(!Number.isFinite(age)||age< -60000||age>15*60000)throw Error('Snapshot expired');
      const snapshotResponse=await fetcher(base+'sources/soco.json?t='+Math.floor(now()/60000),options);
      if(!snapshotResponse.ok){await snapshotResponse.body?.cancel();throw Error('Snapshot unavailable');}
      const snapshot=JSON.parse(new TextDecoder().decode(await readBounded(snapshotResponse.body,2097152)));
      if(snapshot?.ok!==true||!Array.isArray(snapshot.matches))throw Error('Invalid snapshot');
      const {socoCatalog}=await import('./soco_catalog.mjs');
      const publicData=socoCatalog(JSON.stringify({code:200,data:snapshot.matches.map(row=>({...row,hostName:row.home_team,guestName:row.away_team}))}),{now:now()});
      publicData.generated_at=updated;publicData.fallback_transport='github_snapshot';
      response=Response.json(publicData);
    }
   }
   if(!response.ok){await response.body?.cancel();const failure=new Error('Upstream unavailable');failure.status=response.status>=400&&response.status<600?response.status:502;failure.negative=response.status>=500;throw failure;}
   const type=response.headers.get('Content-Type')||'';
   if(spec.image?!/^image\/(?:png|jpe?g|webp)(?:;|$)/i.test(type):!/application\/json/i.test(type)){
    await response.body?.cancel();throw Error('Invalid public response');
   }
   const bytes=request.method==='HEAD'?new Uint8Array():await readBounded(response.body,spec.image?1048576:2097152);
   const entry={bytes,type,until:now()+spec.ttl*1000};
   if(spec.ttl&&request.method!=='HEAD'){
    const old=cache.get(cacheKey);if(old)cachedBytes-=old.bytes.byteLength;
    cache.delete(cacheKey);cache.set(cacheKey,entry);cachedBytes+=bytes.byteLength;
    while(cache.size>128||cachedBytes>8388608){const key=cache.keys().next().value;cachedBytes-=cache.get(key).bytes.byteLength;cache.delete(key);}
   }
   return entry;
  }finally {clearTimeout(timer);}
  })();
  if(spec.ttl&&!fresh){
   inflight.set(cacheKey,fill);
   fill.finally(()=>{if(inflight.get(cacheKey)===fill)inflight.delete(cacheKey);}).catch(()=>{});
  }
  try{return reply(await fill);}
  catch(error){
   if(spec.ttl&&cache.size<256&&(!error?.status||error.negative))cache.set('neg:'+cacheKey,{bytes:new Uint8Array(),type:'',until:now()+8000});
   return error?.status?json({error:'Public source temporarily unavailable.'},error.status)
   :json({error:'Public source temporarily unavailable. Retry shortly.'},502);}
 };
}
