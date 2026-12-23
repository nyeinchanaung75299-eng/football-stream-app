import {footballHighlights} from './football_highlights.mjs';
import {allowRequestRate,allowRate,clientIp} from './rate_limit.mjs';
const cors={'Access-Control-Allow-Origin':'*','Access-Control-Allow-Methods':'GET, OPTIONS','Access-Control-Allow-Headers':'apikey, content-type'};
const pick=(row,fields)=>Object.fromEntries(fields.filter(key=>row[key]!==undefined).map(key=>[key,row[key]]));
function publicEntry(entry,details=false,trusted=false){
 const row=pick(entry,['id','title','provider','league','thumbnail_url','published_at','duration','source_page_url','extended_available','full_available']);
 row.link_count=entry.lines?.length||0;
 // B3-25: raw stream_url/referer/origin/user_agent leave this function
 // only on the gateway-verified Worker path, which re-wraps them in
 // protected /p/ sessions. Direct anonymous callers get metadata only.
 if(details)row.lines=(entry.lines||[]).slice(0,20).map(line=>trusted
  ? {...pick(line,['id','label','stream_url','stream_type','referer','origin','health_status']),playback_verified:false}
  : {...pick(line,['id','label','stream_type','health_status']),stream_url:null,protected_proxy:true,playback_verified:false});
 return row;
}
// B2-01: direct function calls bypass the Worker's limiter, so bound them
// here too, coalesce catalogue fills, and never honour an anonymous
// force-refresh (that cache-busted the publisher on every request).
const cache=new Map(); // key -> {until, body}
const inflight=new Map();
export async function publicHighlightsRequest(request,{fetcher=fetch,trusted=false}={}){
 const reply=(data,status=200,cache='no-store')=>Response.json(data,{status,headers:{...cors,'Cache-Control':cache}});
 // Catalogue entries are public metadata (details carry lines and stay
 // no-store); let CDNs/clients cache the catalogue briefly instead of
 // re-invoking the function for every viewer poll.
 const catalogCache='public, max-age=30, s-maxage=60, stale-while-revalidate=120';
 const catalogHeader=body=>action!=='catalog'?'no-store':body?.stale?'public, max-age=10, s-maxage=10':catalogCache;
 if(request.method==='OPTIONS')return new Response(null,{status:204,headers:cors});
 if(request.method!=='GET')return reply({error:'GET only'},405);
 const params=new URL(request.url).searchParams,action=params.get('action')||'catalog';
 if(!['catalog','details'].includes(action)||(params.get('entry_id')||'').length>128||(params.get('query')||'').length>80)
  return reply({error:'Invalid highlights request'},400);
 if(!allowRequestRate(request,'public-highlights',40))return reply({error:'Too many requests'},429);
 // B3-06 canonical params: equivalent spellings share one cache entry.
 const offsetRaw=params.get('offset')||'0';
 if(!/^\d{1,6}$/.test(offsetRaw)||Number(offsetRaw)>15000)return reply({error:'Invalid highlights request'},400);
 const offset=String(Number(offsetRaw));
 const query=(params.get('query')||'').trim().replace(/\s+/g,' ').toLowerCase();
 const entryId=(params.get('entry_id')||'').trim();
 // Trusted (raw-line) and anonymous (stripped) bodies must never share
 // a cache/inflight entry.
 const key=[action,offset,query,entryId,trusted?'gateway':'public'].join('\n');
 // Bounded refresh: at most 2 forced fills/min/IP and one per key per
 // minute; extra refresh=1 requests serve the normal cached catalogue.
 const wantRefresh=params.get('refresh')==='1';
 const force=wantRefresh&&allowRate('public-highlights-refresh',clientIp(request),2)&&
   Date.now()-(cache.get('force:'+key)?.until||0)>60000;
 if(force){
  // B-27: force markers expire and the map is swept/capped.
  if(cache.size>128)for(const [k,v] of cache)
   if(v.until<=Date.now()-60000)cache.delete(k);
  if(cache.size<256)cache.set('force:'+key,{until:Date.now(),body:null});
 }
 const hit=force?null:cache.get(key);
 if(hit?.body&&hit.until>Date.now())return reply(hit.body,200,catalogHeader(hit.body));
 const negative=cache.get('neg:'+key);
 if(negative&&negative.until>Date.now())return reply({error:'Highlights temporarily unavailable'},503);
 const pending=inflight.get(key);
 if(pending){try{const body=await pending;return reply(body,200,catalogHeader(body));}catch{/* own fill below */}}
 if(inflight.size>=64)return reply({error:'Highlights temporarily unavailable'},503);
 const fill=(async()=>{
  // includeNormal: when the legacy homepage feed is stale (>=36h, seen
  // stuck at 2026-11-21), discover current Normal HL match pages so the
  // public catalogue still shows the latest highlights.
  const data=await footballHighlights({action,provider:'dasfootball',offset,query,entry_id:entryId||null,force},{fetcher,includeNormal:true});
  return {ok:true,source:'highlights',provider:'dasfootball',
   ...pick(data,['has_more','next_offset','total','updated_at','stale','unavailable','warnings']),
   ...(action==='catalog'?{entries:(data.entries||[]).map(row=>publicEntry(row))}:{entry:publicEntry(data.entry,true,trusted)})};
 })();
 inflight.set(key,fill);
 try{
  const body=await fill;
  if(cache.size>128)for(const [k,v] of cache)if(v.until<=Date.now())cache.delete(k);
  if(cache.size>=256&&!cache.has(key))return reply(body,200,catalogHeader(body)); // shed, never evict unexpired
  // A stale catalogue (Normal discovery empty, legacy-only) gets a
  // short cache so the missing match is retried, not pinned.
  cache.set(key,{until:Date.now()+(body.stale?10000:60000),body});
  return reply(body,200,catalogHeader(body));
 }catch{
  if(cache.size<256)cache.set('neg:'+key,{until:Date.now()+10000,body:null});
  return reply({error:'Highlights temporarily unavailable'},503);
 }
 finally{if(inflight.get(key)===fill)inflight.delete(key);}
}
