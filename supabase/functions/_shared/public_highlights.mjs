import {footballHighlights} from './football_highlights.mjs';
import {allowRequestRate,allowRate,clientIp} from './rate_limit.mjs';
const cors={'Access-Control-Allow-Origin':'*','Access-Control-Allow-Methods':'GET, OPTIONS','Access-Control-Allow-Headers':'apikey, content-type'};
const pick=(row,fields)=>Object.fromEntries(fields.filter(key=>row[key]!==undefined).map(key=>[key,row[key]]));
function publicEntry(entry,details=false){
 const row=pick(entry,['id','title','provider','league','thumbnail_url','published_at','duration']);
 row.link_count=entry.lines?.length||0;
 if(details)row.lines=(entry.lines||[]).slice(0,20).map(line=>({...pick(line,['id','label','stream_url','stream_type','referer','origin','user_agent','health_status']),playback_verified:false}));
 return row;
}
// B2-01: direct function calls bypass the Worker's limiter, so bound them
// here too, coalesce catalogue fills, and never honour an anonymous
// force-refresh (that cache-busted the publisher on every request).
const cache=new Map(); // key -> {until, body}
const inflight=new Map();
export async function publicHighlightsRequest(request,{fetcher=fetch}={}){
 const reply=(data,status=200)=>Response.json(data,{status,headers:{...cors,'Cache-Control':'no-store'}});
 if(request.method==='OPTIONS')return new Response(null,{status:204,headers:cors});
 if(request.method!=='GET')return reply({error:'GET only'},405);
 const params=new URL(request.url).searchParams,action=params.get('action')||'catalog';
 if(!['catalog','details'].includes(action)||(params.get('entry_id')||'').length>128||(params.get('query')||'').length>80)
  return reply({error:'Invalid highlights request'},400);
 if(!allowRequestRate(request,'public-highlights',40))return reply({error:'Too many requests'},429);
 const offset=params.get('offset')||'0',query=params.get('query')||'',entryId=params.get('entry_id')||'';
 if(!/^\d{1,6}$/.test(offset))return reply({error:'Invalid highlights request'},400);
 const key=[action,offset,query,entryId].join('\n');
 // Bounded refresh: at most 2 forced fills/min/IP and one per key per
 // minute; extra refresh=1 requests serve the normal cached catalogue.
 const wantRefresh=params.get('refresh')==='1';
 const force=wantRefresh&&allowRate('public-highlights-refresh',clientIp(request),2)&&
   Date.now()-(cache.get('force:'+key)?.until||0)>60000;
 if(force)cache.set('force:'+key,{until:Date.now(),body:null});
 const hit=force?null:cache.get(key);
 if(hit?.body&&hit.until>Date.now())return reply(hit.body);
 const negative=cache.get('neg:'+key);
 if(negative&&negative.until>Date.now())return reply({error:'Highlights temporarily unavailable'},503);
 const pending=inflight.get(key);
 if(pending){try{return reply(await pending);}catch{/* own fill below */}}
 if(inflight.size>=64)return reply({error:'Highlights temporarily unavailable'},503);
 const fill=(async()=>{
  const data=await footballHighlights({action,provider:'dasfootball',offset,query,entry_id:entryId||null,force},{fetcher});
  return {ok:true,source:'highlights',provider:'dasfootball',
   ...pick(data,['has_more','next_offset','total','updated_at','stale','unavailable','warnings']),
   ...(action==='catalog'?{entries:(data.entries||[]).map(row=>publicEntry(row))}:{entry:publicEntry(data.entry,true)})};
 })();
 inflight.set(key,fill);
 try{
  const body=await fill;
  if(cache.size>128)for(const [k,v] of cache)if(v.until<=Date.now())cache.delete(k);
  if(cache.size>=256&&!cache.has(key))return reply(body); // shed, never evict unexpired
  cache.set(key,{until:Date.now()+60000,body});
  return reply(body);
 }catch{
  if(cache.size<256)cache.set('neg:'+key,{until:Date.now()+10000,body:null});
  return reply({error:'Highlights temporarily unavailable'},503);
 }
 finally{if(inflight.get(key)===fill)inflight.delete(key);}
}
