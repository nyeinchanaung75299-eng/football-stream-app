import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import test from 'node:test';
import {GET as proxy} from '../vercel/network-backup/api/proxy.js';
import {GET as logo} from '../vercel/network-backup/api/channel-logo.js';
const source = readFileSync(new URL('../cloudflare/public-api/src/index.js', import.meta.url), 'utf8');
const {default: worker} = await import('data:text/javascript;base64,' + Buffer.from(source).toString('base64'));
const env = {SUPABASE_URL:'https://database.example',SUPABASE_PUBLISHABLE_KEY:'public-test-key'};
const id = '11111111-1111-4111-8111-111111111111';
const origin = 'https://nca-network-backup-test.vercel.app';
function cache() {
 const rows = new Map();
 return {async match(req){return rows.get(req.url)?.clone();},async put(req,res){rows.set(req.url,res.clone());}};
}
async function using(fetcher, action, cached = cache()) {
 const oldFetch = globalThis.fetch, oldCaches = globalThis.caches;
 globalThis.fetch=fetcher;globalThis.caches={default:cached};
 try{return await action();}finally{globalThis.fetch=oldFetch;globalThis.caches=oldCaches;}
}
test('fresh published EPG serves current saved stations without calling any Vercel guide function', async()=>{
 let vercel=0, database=0, snapshots=0, rows;
 const station={id,name:'NBC',epg_source:'US2',epg_id:'NBC.us2'};
 rows=[station];
 await using(async target=>{
  const url=new URL(target);
  if(url.pathname==='/rest/v1/channels'){database++;return Response.json(rows);}
  if(url.hostname==='raw.githubusercontent.com'){snapshots++;return Response.json({ok:true,updated_at:new Date().toISOString(),channels:[
   {...station,matchedEPG:true,programmes:[{start:Date.now(),end:Date.now()+3600000,title:'Live football',key_data:'private'}]},
   {...station,id:'deleted-station'},
  ]});}
  if(url.hostname.endsWith('.vercel.app'))vercel++;
  throw Error('A paused service must not be required');
 },async()=>{
  const response=await worker.fetch(new Request('https://worker.example/tv-schedule'),env,{});
  assert.equal(response.status,200);
  const body=await response.json();assert.equal(body.channels.length,1);
  assert.equal(body.channels[0].matchedEPG,true);assert(!JSON.stringify(body).includes('private'));
  const cached=await worker.fetch(new Request('https://worker.example/tv-schedule'),env,{});
  assert.equal(cached.headers.get('X-NCA-Cached-Guide'),'1');
  assert.equal(cached.headers.get('Cache-Control'),'public, max-age=30');assert.equal((await cached.json()).channels.length,1);
  assert.equal(database,1);assert.equal(snapshots,1);
  rows=[];
  const fresh=await worker.fetch(new Request('https://worker.example/tv-schedule?fresh=1'),env,{});
  assert.equal(fresh.headers.get('Cache-Control'),'no-store');
  assert.equal((await fresh.json()).channels.length,0);assert.equal(database,2);
  assert.equal(vercel,0);
 });
});
test('public catalog caching reuses one backend read and explicit mutation refresh sees deletions immediately',async()=>{
 let calls=0,rows=[{id,name:'Saved station'}];
 await using(async target=>{assert.equal(new URL(target).pathname,'/rest/v1/channels');calls++;return Response.json(rows);},async()=>{
  const get=path=>worker.fetch(new Request('https://worker.example'+path),env,{});
  assert.equal((await (await get('/channels')).json()).channels.length,1);
  rows=[];
  assert.equal((await (await get('/channels')).json()).channels.length,1);assert.equal(calls,1);
  const fresh=await get('/channels?fresh=1');assert.equal(fresh.headers.get('Cache-Control'),'no-store');
  assert.equal((await fresh.json()).channels.length,0);assert.equal(calls,2);
 });
});
test('a thumbnail looks up one active channel once, caches image bytes and never forwards caller credentials',async()=>{
 let database=0,images=0;
 await using(async(target,init)=>{
  const url=new URL(target);assert.equal(new Headers(init?.headers).get('Authorization'),null);
  if(url.hostname==='database.example'){
   database++;assert.equal(new Headers(init.headers).get('apikey'),'public-test-key');assert.equal(url.searchParams.get('select'),'image_url');assert.equal(url.searchParams.get('id'),'eq.'+id);
   return Response.json([{image_url:'https://images.example/known.png'}]);
  }
  assert.equal(url.href,'https://images.example/known.png');images++;
  assert.equal(new Headers(init?.headers).get('apikey'),null);
  assert.equal(new Headers(init?.headers).get('User-Agent'),'Mozilla/5.0');
  assert.equal(init.redirect,'manual');
  return new Response(Uint8Array.from([137,80,78,71,13,10,26,10]),{headers:{'Content-Type':'image/png'}});
 },async()=>{
  const get=()=>worker.fetch(new Request('https://worker.example/channel-logos/'+id,
   {headers:{Authorization:'Bearer private-session'}}),{...env,SUPABASE_URL:env.SUPABASE_URL+'\n',SUPABASE_PUBLISHABLE_KEY:env.SUPABASE_PUBLISHABLE_KEY+'\n'},{});
  for(let i=0;i<2;i++){const r=await get();assert.equal(r.status,200);assert.equal((await r.arrayBuffer()).byteLength,8);}
  assert.equal(database,1);assert.equal(images,1);
 });
});
test('thumbnail inputs cannot choose a private upstream or turn the route into an arbitrary URL proxy',async()=>{
 let calls=0;
 await using(async target=>{calls++;assert.equal(new URL(target).hostname,'database.example');return Response.json([{image_url:'http://127.0.0.1/private'}]);},async()=>{
  const r=await worker.fetch(new Request('https://worker.example/channel-logos/'+id+'?url=https://attacker.example'),env,{});
  assert.equal(r.status,404);assert.equal(calls,1);
 });
});
test('shared Cloudflare host forwards Auth/REST credentials unchanged and never caches private responses',async()=>{
 await using(async target=>{
  assert(target instanceof Request);assert.equal(target.headers.get('Authorization'),'Bearer user-session');
  assert.equal(target.headers.get('apikey'),'caller-public-key');
  return Response.json({error:'not authorized'}, {status:403});
 },async()=>{
  const r=await worker.fetch(new Request('https://worker.example/rest/v1/profiles',
   {headers:{Authorization:'Bearer user-session',apikey:'caller-public-key'}}),env,{});
  assert.equal(r.status,403);assert.equal(r.headers.get('Cache-Control'),'no-store');
 });
});
test('public metadata keeps canonical static/logo/playback URLs and has CDN TTLs; Auth and signed streams do not',async()=>{
 await using(async()=>Response.json({channels:[{id,image_url:'https://raw.githubusercontent.com/owner/repo/main/logo.png'}],
  streams:[{url:'https://football-api.nyeinchanaung.us.ci/p/private-session'}]}),async()=>{
  const channels=await proxy(new Request(origin+'/channels'));
  assert.equal(channels.headers.get('Vercel-CDN-Cache-Control'),'public, s-maxage=30, stale-while-revalidate=60, stale-if-error=300');
  assert.equal((await channels.json()).channels[0].image_url,'https://raw.githubusercontent.com/owner/repo/main/logo.png');
  for(const path of ['/channels?fresh=1','/matches/'+id+'/streams','/auth/v1/user']){
   const r=await proxy(new Request(origin+path));assert.equal(r.headers.get('Cache-Control'),'no-store');
   assert.equal(r.headers.get('Vercel-CDN-Cache-Control'),null);await r.body.cancel();
  }
 });
});
test('JSON relay returns the first chunk before the complete body and preserves the metadata deadline',async()=>{
 let body;
 await using(async()=>new Response(new ReadableStream({start(c){body=c;c.enqueue(new TextEncoder().encode('{"channels":['));}}),
 {headers:{'Content-Type':'application/json'}}),async()=>{
  const response=await proxy(new Request(origin+'/channels'));
  const reader=response.body.getReader();assert.equal(new TextDecoder().decode((await reader.read()).value),'{"channels":[');
  body.enqueue(new TextEncoder().encode(']}'));body.close();
  assert.equal(new TextDecoder().decode((await reader.read()).value),']}');assert.equal((await reader.read()).done,true);
 });
});
test('legacy Vercel thumbnails make one cached Worker request, with no catalog download or JSON parsing',async()=>{
 let calls=0;
 await using(async(target,init)=>{calls++;assert.equal(new URL(target).pathname,'/channel-logos/'+id);
  assert.equal(new Headers(init.headers).get('Authorization'),null);
  return new Response(new Uint8Array([137,80,78,71,13,10,26,10]),{headers:{'Content-Type':'image/png'}});
 },async()=>{
  const r=await logo(new Request(origin+'/api/channel-logo?id='+id));assert.equal(r.status,200);
  assert.equal(r.headers.get('Vercel-CDN-Cache-Control'),'public, s-maxage=86400, stale-while-revalidate=86400');await r.body.cancel();assert.equal(calls,1);
 });
});

test('guide cache hits restore the short browser TTL instead of inheriting the zone default',async()=>{
 const cached={async match(request){
  if(new URL(request.url).pathname==='/_published-guide-response')return Response.json({channels:[]},{headers:{'X-NCA-Cached-Guide':'1','Cache-Control':'public, max-age=14400','Age':'12','CF-Cache-Status':'HIT'}});
 },async put(){throw Error('A cache hit must not reprocess the guide');}};
 await using(async()=>{throw Error('A cache hit must not fetch upstreams');},async()=>{
  const r=await worker.fetch(new Request('https://worker.example/tv-schedule'),env,{});
  assert.equal(r.status,200);assert.equal(r.headers.get('Cache-Control'),'public, max-age=30');
  assert.equal(r.headers.get('Age'),null);assert.equal(r.headers.get('CF-Cache-Status'),null);
  assert.deepEqual(await r.json(),{channels:[]});
 },cached);
});

test('Worker team images use supported manual redirects and never follow a redirected upstream',async()=>{
 let redirect=false;
 await using(async(target,init)=>{
  assert.equal(init.redirect,'manual');
  if(redirect)return new Response(null,{status:302,headers:{Location:'https://127.0.0.1/private'}});
  return new Response(new Uint8Array([137,80,78,71,13,10,26,10]),{headers:{'Content-Type':'image/png'}});
 },async()=>{
  const get=(id=123)=>worker.fetch(new Request('https://worker.example/team-logos/'+id),env,{});
  const image=await get();assert.equal(image.status,200);assert.equal((await image.arrayBuffer()).byteLength,8);
  redirect=true;const blocked=await get(124); // uncached id hits upstreamassert.equal(blocked.status,502);assert.equal(blocked.headers.get('Location'),null);
 });
});

test('unavailable programme origin still refreshes saved channels without claiming fresh programmes', async () => {
 const station = {id, name:'NBC', epg_source:'US2', epg_id:'current'};
 const old = Date.now() - 24 * 3600000;
 const changed = {id:'changed', name:'Changed', epg_source:'US2', epg_id:'new-id'};
 const removed = {id:'removed', name:'Removed', epg_source:'US2', epg_id:'old-id'};
 const programmes = [{start: Date.now(), title: 'Cached programme'}];
 let catalogAvailable = true;
 await using(async request => {
  const url = new URL(request);
  if (url.pathname === '/rest/v1/channels' && catalogAvailable) return Response.json([station, changed]);
  if (url.hostname === 'raw.githubusercontent.com') {
   return Response.json({ok:true, updated_at:new Date(old).toISOString(),
    channels:[{...station, matchedEPG:true, programmes}]});
  }
  return new Response('Deployment disabled', {status:402});
 }, async () => {
  const today = new Date(Date.now() + 6.5 * 3600000).toISOString().slice(0, 10); // Asia/Yangon civil date
  const base = 'https://worker.example/tv-schedule?date=' + today + '&days=3';
  const clean = await worker.fetch(new Request(base), env, {});
  assert.equal(clean.status, 200);
  const fallback = await clean.json();
  assert.deepEqual(fallback.channels.map(row => row.id), [id, 'changed']);
  assert.equal(fallback.matched_channels, 0);
  assert.equal(fallback.updated_at, null);
  assert.equal(fallback.sources.at(-1).ok, false);
  assert(fallback.channels.every(row => !row.matchedEPG && row.programmes.length === 0));

  const updatedAt = new Date().toISOString();
  await globalThis.caches.default.put(
   new Request('https://worker.example/_nca-public-epg-cache?date=' + today + '&days=3'),
   Response.json({updated_at:updatedAt, channels:[
    {...station, matchedEPG:true, programmes},
    {...changed, epg_id:'old-id', matchedEPG:true, programmes},
    {...removed, matchedEPG:true, programmes},
   ]}),
  );
  const response = await worker.fetch(new Request(base + '&fresh=1'), env, {});
  assert.equal(response.status, 200);
  assert.equal(response.headers.get('Cache-Control'), 'no-store');
  const result = await response.json();
  assert.equal(result.matched_channels, 1);
  assert.equal(result.updated_at, updatedAt);
  assert.deepEqual(result.channels.map(row => [row.id, row.programmes.length]), [[id, 1], ['changed', 0]]);

  catalogAvailable = false;
  const unavailable = await worker.fetch(new Request(base + '&fresh=1'), env, {});
  assert.equal(unavailable.status, 502);
 });
});

test('S2 public metadata ETag revalidates as 304; fresh bypass has no ETag',async()=>{
 await using(async()=>Response.json([{id,name:'Saved station'}]),async()=>{
  const first=await worker.fetch(new Request('https://worker.example/channels'),env,{});
  assert.equal(first.status,200);
  const etag=first.headers.get('ETag');assert.ok(/^W\/"[0-9a-f]{32}"$/ .test(etag));
  await first.json();
  const revalidated=await worker.fetch(new Request('https://worker.example/channels',
   {headers:{'If-None-Match':etag}}),env,{});
  assert.equal(revalidated.status,304);
  assert.equal(revalidated.headers.get('ETag'),etag);
  assert.equal(await revalidated.text(),'');
  const fresh=await worker.fetch(new Request('https://worker.example/channels?fresh=1',
   {headers:{'If-None-Match':etag}}),env,{});
  assert.equal(fresh.status,200);assert.equal(fresh.headers.get('ETag'),null);
  await fresh.json();
 });
});

test('S4 team logo ETag revalidates as 304',async()=>{
 await using(async()=>new Response(new Uint8Array([137,80,78,71,13,10,26,10]),
  {headers:{'Content-Type':'image/png'}}),async()=>{
  const first=await worker.fetch(new Request('https://worker.example/team-logos/123'),env,{});
  const etag=first.headers.get('ETag');assert.ok(etag);await first.arrayBuffer();
  const revalidated=await worker.fetch(new Request('https://worker.example/team-logos/123',
   {headers:{'If-None-Match':etag}}),env,{});
  assert.equal(revalidated.status,304);
 });
});
