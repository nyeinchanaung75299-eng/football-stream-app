import assert from 'node:assert/strict';
import {test} from 'node:test';
import {readFileSync,existsSync} from 'node:fs';
import {stripTypeScriptTypes} from 'node:module';
import {highlightSources,highlightLine,parseDasHighlights,checkHighlightLine,footballHighlights} from '../supabase/functions/_shared/football_highlights.mjs';
const html = rows => '<script type="application/ld+json">'+JSON.stringify({'@type':'ItemList',itemListElement:rows})+'</script>';
const video = {'@type':'VideoObject',name:'Home vs Away',url:'https://dasfootball.com/home-vs-away-highlights-2026-11-12/',embedUrl:'https://cdn.example.org/highlight.mp4'};
const response = body => new Response(body,{headers:{'Content-Type':'text/html'}});
const cards=rows=>Response.json({cards:rows.map(row=>({slug:new URL(row.url).pathname.replace(/^\/+|\/+$/g,''),title:row.name})),hasMore:false});

test('only native highlight media and safe non-secret headers are accepted',()=>{
  const line=highlightLine({link:'https://cdn.example.org/h.mp4|Referer=https://site.example.org/game&Origin=https://site.example.org&User-agent=Player&Cookie=secret&accountToken=secret'});
  assert.equal(line.stream_type,'mp4');assert.equal(line.referer,'https://site.example.org/game');
  assert.equal(line.user_agent,'Player');assert.equal(JSON.stringify(line).includes('secret'),false);
  for(const link of ['http://127.0.0.1/x.m3u8','http://0x7f000001/x.mp4','https://user:pass@cdn.example.org/a.mp4','https://cdn.example.org/player.html'])
    assert.equal(highlightLine({link}),null);
  assert.equal(highlightLine({link:'https://cdn.example.org/a.m3u8',drm_key:'configured-key'}),null);
});
test('DasFootball public structured videos provide real upload dates and native links only',()=>{
  const data=[{'@type':'ItemList',itemListElement:[{'@type':'VideoObject',name:'Home vs Away',
    url:'https://dasfootball.com/home-vs-away-highlights-2026-11-12/',embedUrl:'https://cdn.example.org/highlight.mp4',
    uploadDate:'2026-11-12T22:12:00Z',thumbnailUrl:['https://cdn.example.org/cover.jpg']},
    {'@type':'VideoObject',name:'Outside page',url:'https://other.example.org/highlights/',embedUrl:'https://cdn.example.org/x.mp4'}]}];
  const result=parseDasHighlights('<script type="application/ld+json">'+JSON.stringify(data)+'</script>');
  assert.equal(result.length,1);assert.equal(result[0].lines[0].stream_type,'mp4');
  assert.equal(result[0].published_at,'2026-11-12T22:12:00.000Z');
});
test('HTTP 200 HTML is invalid media, a real HLS manifest is reachable but never playback-verified',async()=>{
  const line=highlightLine({link:'https://cdn.example.org/a.m3u8'});
  const invalid=await checkHighlightLine(line,{fetcher:async()=>new Response('<html>Access denied</html>')});
  assert.equal(invalid.status,'invalid_media');
  const valid=await checkHighlightLine(line,{fetcher:async()=>new Response('#EXTM3U\n#EXTINF:5\npart.ts')});
  assert.equal(valid.status,'reachable');assert.equal(valid.playback_verified,false);
});
test('media probe validates MP4 signature and rejects a redirect into a private network',async()=>{
  const mp4=await checkHighlightLine(highlightLine({link:'https://cdn.example.org/a.mp4'}),{
    fetcher:async()=>new Response(new Uint8Array([0,0,0,24,102,116,121,112]))});
  assert.equal(mp4.status,'reachable');
  let calls=0;
  const denied=await checkHighlightLine(highlightLine({link:'https://cdn.example.org/a.m3u8'}),{
    fetcher:async()=>{calls++;return new Response(null,{status:302,headers:{location:'http://127.0.0.1/a.m3u8'}});}});
  assert.equal(denied.status,'failed');assert.equal(calls,1);
});
test('unextractable website players are excluded; a native embed URL survives a non-native content URL',()=>{
  const rows=parseDasHighlights(html([
    {...video,contentUrl:'https://dasfootball.com/player/',embedUrl:'https://cdn.example.org/a.mp4'},
    {...video,url:'https://dasfootball.com/other-highlights/',contentUrl:'https://youtube.com/watch?v=123',embedUrl:'https://youtube.com/embed/123'},
    {...video,url:'https://dasfootball.com/replay-highlights/',name:'FULL MATCH Home vs Away'},
  ]));
  assert.equal(rows.length,1);assert.equal(rows[0].lines[0].stream_url,'https://cdn.example.org/a.mp4');
});
test('repeated pages and duplicate native URLs appear once while distinct HLS and MP4 links survive',()=>{
  const rows=parseDasHighlights(html([video,{...video,contentUrl:video.embedUrl},
    {...video,contentUrl:'https://cdn.example.org/highlight.m3u8'}]));
  assert.equal(rows.length,1);assert.equal(rows[0].lines.length,2);
});
test('retired sources are removed and rejected before any network request',async()=>{
  assert.deepEqual(highlightSources.map(x=>x.id),['dasfootball']);
  let calls=0;const fetcher=async()=>{calls++;return response('');};
  for(const provider of ['darkbyte','hoofoot','reddit','soccerfullmatch','scorebat','https://private.example.org/'])
    await assert.rejects(footballHighlights({provider},{fetcher}),/Unsupported/);
  assert.equal(calls,0);
});
test('an initial source outage is explicit with no fabricated links or player fallback',async()=>{
  const result=await footballHighlights({provider:'dasfootball',force:true},{fetcher:async()=>new Response('denied',{status:503})});
  assert.equal(result.unavailable,true);assert.deepEqual(result.entries,[]);
});
test('catalogue calls coalesce; extraction checks only requested link bytes and retains successful data after a failed refresh',async()=>{
  let calls=0,failed=false;
  const fetcher=async target=>{calls++;if(target===video.embedUrl)return new Response(new Uint8Array([0,0,0,24,102,116,121,112]),{status:206});
    if(target===video.url)return response(html([video]));assert.equal(target,'https://dasfootball.com/api/homepage-posts/?offset=0');
    await new Promise(resolve=>setTimeout(resolve,5));
    return failed?new Response('unavailable',{status:503}):cards([video]);};
  const a={provider:'dasfootball',force:true};
  const [one,two]=await Promise.all([footballHighlights(a,{fetcher}),footballHighlights(a,{fetcher})]);
  assert.equal(calls,1);assert.equal(one.total,1);assert.deepEqual(one,two);
  const details=await footballHighlights({provider:'dasfootball',action:'details',entry_id:one.entries[0].id},{fetcher});
  assert.equal(details.entry.lines[0].stream_url,video.embedUrl);assert.equal(calls,3);
  assert.equal(details.entry.lines[0].link_check.status,'reachable');
  await footballHighlights({provider:'dasfootball',action:'details',entry_id:one.entries[0].id},{fetcher});assert.equal(calls,3);
  failed=true;const stale=await footballHighlights(a,{fetcher});
  assert.equal(stale.stale,true);assert.equal(stale.entries.length,1);assert.equal(stale.updated_at,one.updated_at);
});
test('unpublished entry and line URLs cannot turn extraction into an arbitrary URL fetch',async()=>{
  let calls=0;const fetcher=async url=>{calls++;assert.equal(url,'https://dasfootball.com/');return response(html([video]));};
  await assert.rejects(footballHighlights({provider:'dasfootball',action:'check',entry_id:'https://private.example.org/video.mp4',line_id:'fake'},{fetcher}));
  assert.equal(calls,0); // The previous fresh public catalogue is reused.
});
test('Get links excludes unreachable URLs instead of returning website or video-player fallbacks',async()=>{
  const fetcher=async url=>url.includes('/api/homepage-posts/')?cards([video]):url===video.url?response(html([{...video,embedUrl:'https://cdn.example.org/deleted.mp4'}])):new Response('gone',{status:404});
  const data=await footballHighlights({force:true},{fetcher});
  const details=await footballHighlights({action:'details',entry_id:data.entries[0].id},{fetcher});
  assert.deepEqual(details.entry.lines,[]);
  const list=await footballHighlights({}, {fetcher});assert.equal(list.entries.length,1);assert.deepEqual(list.entries[0].lines,[]);
});
test('Highlights ships no player asset; browser launch is DasFootball-page only',()=>{
  assert.equal(existsSync(new URL('../admin_app/web/highlight_player.html',import.meta.url)),false);
  const page=readFileSync(new URL('../admin_app/lib/screens/highlights_page.dart',import.meta.url),'utf8')
    +readFileSync(new URL('../admin_app/lib/widgets/dasfootball_fallback.dart',import.meta.url),'utf8');
  // Extended/Full fallback may open only a verified DasFootball match page.
  assert.match(page,/uri\.host != 'dasfootball\.com'/);
});
test('highlight requests remain behind existing Admin authentication and role checks',async()=>{
  const path=new URL('../supabase/functions/source-match-list/index.ts',import.meta.url);
  let code=readFileSync(path,'utf8').replace(/^import .*jsr:.*;\n/gm,'')
    .replace(/(['"])(\.\.\/_shared\/[^'"]+\.mjs)\1/g,(_,q,p)=>JSON.stringify(new URL(p,path).href));
  let handler,role='viewer';
  const before=globalThis.Deno;
  globalThis.Deno={env:{get:()=> 'test-value'},serve:fn=>handler=fn};
  code='const createClient=()=>({rpc:(name)=>{if(name!=="check_source_match_admin_session")throw Error("Unexpected Admin verification request");return {abortSignal:async()=>({data:globalThis.__highlightTestRole,status:200})};}});\n'+code;
  try {
    await import('data:text/javascript;base64,'+Buffer.from(stripTypeScriptTypes(code)).toString('base64'));
    assert.equal((await handler(new Request('https://api.example.org/function',{method:'POST',body:'{"source":"highlights"}'}))).status,401);
    globalThis.__highlightTestRole=role;
    const request=()=>new Request('https://api.example.org/function',{method:'POST',headers:{authorization:'Bearer fixture'},body:'{"source":"highlights","provider":"dasfootball"}'});
    assert.equal((await handler(request())).status,403);
    globalThis.__highlightTestRole='invalid_session';
    assert.equal((await handler(request())).status,401);
    globalThis.__highlightTestRole='admin';
    const response=await handler(request());assert.equal(response.status,200);assert.equal((await response.json()).source,'highlights');
  } finally {globalThis.Deno=before;delete globalThis.__highlightTestRole;}
});
test('recent date page without ItemList still lists its Normal HL fixture',async()=>{
  // Regression 2026-12-22: DasFootball Dec 21/22 date pages linked
  // Chelsea vs Aston Villa but carried no ItemList, so the catalogue
  // stopped at Dec 20 matches and Chelsea disappeared.
  const match='https://dasfootball.com/match/chelsea-vs-aston-villa-2026-12-21-209689/';
  const fetcher=async url=>{
    if(url.includes('/api/homepage-posts/'))
      return Response.json({cards:[],hasMore:false});
    if(url==='https://dasfootball.com/?date=2026-12-21')
      return response('<a href="/match/chelsea-vs-aston-villa-2026-12-21-209689/">Chelsea</a>');
    if(url===match)
      return response('<title>Chelsea vs Aston Villa Highlights</title><button>Highlights</button>');
    return response('<html></html>');
  };
  const data=await footballHighlights(
    {provider:'dasfootball',action:'catalog',offset:0,query:'',force:true},
    {fetcher,includeDateCatalogue:true,now:Date.parse('2026-12-22T16:00:00Z')});
  assert.equal(data.entries[0].title,'Chelsea vs Aston Villa');
  assert.equal(data.entries[0].match_date,'2026-12-21');
});

test('Normal discovery gets its own deadline after a slow legacy fetch',async()=>{
 const match='https://dasfootball.com/match/arsenal-vs-liverpool-2026-12-21-209690/';
 const fetcher=async(url,options)=>{
  const wait=ms=>new Promise((resolve,reject)=>{
   const timer=setTimeout(resolve,ms);
   options?.signal?.addEventListener('abort',()=>{clearTimeout(timer);reject(Error('aborted'));},{once:true});
  });
  if(url.includes('/api/search/')){await wait(2700);return Response.json([]);}
  if(url===match){await wait(2000);return response('<title>Arsenal vs Liverpool Highlights</title><button>Highlights</button>');}
  await wait(1600);
  return response(url==='https://dasfootball.com/'?'<a href="'+match+'">Arsenal</a>':'<html></html>');
 };
 const data=await footballHighlights({force:true,query:'arsenal'},{fetcher,includeNormal:true});
 assert.equal(data.entries[0]?.title,'Arsenal vs Liverpool');
});

test('legacy-only catalogue while Normal discovery is empty is short-cached, then retries',async()=>{
 const match='https://dasfootball.com/match/chelsea-vs-aston-villa-2026-12-21-209689/';
 let rounds=0;
 const fetcher=async url=>{
  if(url.includes('/api/search/'))return Response.json([]);
  if(url===match)return response('<title>Chelsea vs Aston Villa Highlights</title><button role="tab">Highlights</button><button role="tab">Extended HL</button><button role="tab">Full Match</button>');
  if(url==='https://dasfootball.com/'){rounds++;return response(rounds<2?'<html></html>':'<a href="'+match+'">Chelsea</a>');}
  return response('<html></html>');
 };
 const realNow=Date.now;let now=realNow();
 Date.now=()=>now;
 try{
  const first=await footballHighlights({force:true,query:'chelsea'},{fetcher,includeNormal:true});
  assert.deepEqual(first.entries,[]);
  assert.equal(first.stale,true);
  assert(first.warnings.some(w=>w.includes('Normal HL match pages could not be refreshed')));
  const cached=await footballHighlights({query:'chelsea'},{fetcher,includeNormal:true});
  assert.deepEqual(cached.entries,[]);assert.equal(rounds,1);
  now+=31000;
  const retried=await footballHighlights({query:'chelsea'},{fetcher,includeNormal:true});
  assert.equal(rounds,2);
  assert.equal(retried.entries[0].title,'Chelsea vs Aston Villa');
  assert.equal(retried.entries[0].extended_available,true);
  assert.equal(retried.entries[0].full_available,true);
 }finally{Date.now=realNow;}
});
