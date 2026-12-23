import {test} from 'node:test';
import assert from 'node:assert/strict';
import {createHash} from 'node:crypto';
import {NEW_GITHUB_SOURCES,HUB_GITHUB_SOURCES,normalizeGithubDocument,readGithubDocuments} from '../supabase/functions/_shared/github_source_formats.mjs';
import {githubCatalogEntries,fetchConnectedGithubCatalog} from '../supabase/functions/_shared/connected_github_catalog.mjs';
import {parseRepositoryMatches,mergeRepositoryMatches} from '../supabase/functions/_shared/repository_matches.mjs';
import {_resetRepositoryTreesCache} from '../supabase/functions/_shared/repository_trees.mjs';
test.beforeEach(()=>_resetRepositoryTreesCache());
const sha='a'.repeat(40),url='https://cdn.example.org/sports.m3u8';
const eventInfo={teamA:'Newcastle',teamB:'Arsenal',eventName:'Premier League',eventCat:'Football',startTime:'2026/11/21 17:30:00 +0000'};
test('connected committed formats expose native lines through the existing catalog and fixture flow',async()=>{
 const payloads=[{channels:[{id:'live',name:'[Live] Newcastle vs Arsenal - HD',category:'live_sports',servers:[{name:'HD',stream_url:url},{name:'Hidden',publish:'0',stream_url:'https://cdn.example.org/hidden.m3u8'}]}]},
  [{id:1,title:'Newcastle vs Arsenal',cat:'Football',event:{...eventInfo,name:'Premier League',category:'Football',startTimeUTC:eventInfo.startTime},dashStreams:[{title:'HD',url}]}],
  {matches:[{event_name:'Newcastle vs Arsenal',Category:'Football',eventInfo,streams:[{channel_name:'HD',stream_url:url}]}]},
  [{id:1,title:'Newcastle vs Arsenal',cat:'Football',eventInfo,decoded_channels:[{title:'HD',link:url}]}],
  {matches:[{title:'Newcastle vs Arsenal',category:'Football',time:'TODAY · 5:30 PM',streams:[{name:'HD',url}]}]}];
 const fixtures=[];
 for(const [i,source] of NEW_GITHUB_SOURCES.entries()){
  const rows=normalizeGithubDocument(source.repository,'fixture.json',payloads[i]);
  const entries=await githubCatalogEntries(source,[{path:'fixture.json',rows}],sha);
  assert.equal(entries.length,1);assert.equal(entries[0].provider,source.provider);assert.equal(entries[0].streams.length,1);
  assert.equal(entries[0].event_meta.source_repository,source.repository);
  fixtures.push(...parseRepositoryMatches(JSON.stringify(rows),{repository:source.repository,source_file:'fixture.json'}));
 }
 const merged=await mergeRepositoryMatches(fixtures,{now:Date.parse('2026-11-21T17:00:00Z')});
 assert.equal(merged.length,2);assert(merged.every(row=>row.streams.length===1));
 // The untimed SM IPTV listing supplies no independent kickoff evidence.
 assert.equal(merged.find(row=>row.event_meta.kickoff_at).event_meta.repositories.length,3);
 const row=normalizeGithubDocument(NEW_GITHUB_SOURCES[2].repository,'Sports_data.json',{matches:[{Category:'American football',eventInfo,streams:[{stream_url:url}]}]});
 assert.equal(parseRepositoryMatches(JSON.stringify(row),{repository:NEW_GITHUB_SOURCES[2].repository}).length,0);
});
test('unknown source clocks remain undated and token/API references are not executed',async()=>{
 const source=NEW_GITHUB_SOURCES[2];
 const rows=normalizeGithubDocument(source.repository,'Sports_data.json',{matches:[{Category:'Football',eventInfo:{...eventInfo,startTime:'21/11/2026 11:00:00 PM'},streams:[{channel_name:'Token',tokenApi:'https://tokens.example.org/private'}]}]});
 const parsed=parseRepositoryMatches(JSON.stringify(rows),{repository:source.repository});
 assert.equal(parsed[0].kickoff_at,null);assert.equal(parsed[0].streams.length,0);
 const old=normalizeGithubDocument(source.repository,'Sports_data.json',{matches:[{Category:'Football',eventInfo:{...eventInfo,startTime:'01/10/2026 11:00:00 PM'},streams:[{stream_url:url}]}]});
 const dated=parseRepositoryMatches(JSON.stringify([{eventInfo,cat:'Football',streams:[{link:'https://cdn.example.org/current.m3u8'}]}]),{repository:'Roshavarma/cfy'});
 const merged=await mergeRepositoryMatches([...dated,...parseRepositoryMatches(JSON.stringify(old),{repository:source.repository})],{now:Date.parse('2026-11-21T17:00:00Z')});
 assert.equal(merged.length,2);assert.equal(merged.find(r=>r.event_meta.kickoff_at)?.streams.length,1);
});
test('DudeTV reads reviewed referenced channel JSONs and verifies each Git blob before use',async()=>{
 const source=NEW_GITHUB_SOURCES[3],payloads={
  'public_decrypted/events_with_channels.json':[],
  'public_decrypted/cats/sports.json':[{id:'1',title:'Sports HD',cat:'Sports',formats:['HD']}],
  'public_decrypted/channels/1.json':[{title:'HD',link:url}],
 };
 const texts=Object.fromEntries(Object.entries(payloads).map(([k,v])=>[k,JSON.stringify(v)]));
 const tree={sha,truncated:false,tree:Object.entries(texts).map(([path,text])=>({path,type:'blob',size:Buffer.byteLength(text),sha:createHash('sha1').update('blob '+Buffer.byteLength(text)+'\0').update(text).digest('hex')}))};
 let calls=0;const fetcher=async address=>{calls++;const path=address.split('/'+sha+'/')[1];assert(path in texts);return new Response(texts[path]);};
 const docs=await readGithubDocuments(source.repository,tree,{fetcher});
 const entries=await githubCatalogEntries(source,docs,sha);
 assert.equal(calls,3);assert.equal(entries[0].streams.length,1);
 await assert.rejects(readGithubDocuments(source.repository,tree,{fetcher:async()=>new Response('[]')}),/blob verification/);
});
test('unchanged source rows are reused and unavailable source rows are retained without re-downloading channels',async()=>{
 const repositories=['darkbyteprojects/iptv_png',...HUB_GITHUB_SOURCES.map(x=>x.repository)];
 const previous=repositories.map((repository,i)=>({id:'cached-'+i,streams:[],event_meta:{source_repository:repository,source_revision:sha,catalog_schema_version:3,source_parser_version:repository==='sportlive18/NNN'?6:1}}));
 for(const missing of [false,true]){
  _resetRepositoryTreesCache(); // each fixture is a fresh mirror scenario
  let calls=0;
  const result=await fetchConnectedGithubCatalog({previous,fetcher:async address=>{
   calls++;assert(address.endsWith('/repository-trees.json'));
   return Response.json({fetched_at:new Date().toISOString(),repositories:Object.fromEntries(repositories.map((r,i)=>[r,missing&&i===4?{status:404}:{sha,truncated:false,tree:[]}]))});
  }});
  assert.equal(calls,1);assert.equal(result.entries.length,repositories.length);assert.equal(result.complete,!missing);
  assert.equal(result.entries[4],previous[4]);
 }
});
test('one failed file leaves its last catalog while a healthy changed repository still updates',async()=>{
 const repos=['darkbyteprojects/iptv_png',...HUB_GITHUB_SOURCES.map(x=>x.repository)];
 const previous=repos.map((repository,i)=>({id:'saved-'+i,streams:[],event_meta:{source_repository:repository,source_revision:sha,catalog_schema_version:3,source_parser_version:repository==='sportlive18/NNN'?6:1}}));
 const payload=JSON.stringify({matches:[{event_name:'Newcastle vs Arsenal',Category:'Football',eventInfo,streams:[{stream_url:url}]}]});
 const blob={type:'blob',path:'Sports_data.json',size:Buffer.byteLength(payload),sha:createHash('sha1').update('blob '+Buffer.byteLength(payload)+'\0').update(payload).digest('hex')};
 const trees=Object.fromEntries(repos.map((r,i)=>[r,{sha:i===1?'b'.repeat(40):i===3?'c'.repeat(40):sha,truncated:false,
  tree:i===3?[blob]:i===1?[{...blob,path:'output/channels.json'}]:[]}]));
 const result=await fetchConnectedGithubCatalog({previous,fetcher:async address=>{
  if(address.endsWith('repository-trees.json'))return Response.json({fetched_at:new Date().toISOString(),repositories:trees});
  if(address.endsWith('Sports_data.json'))return new Response(payload);
  return new Response('',{status:503});
 }});
 assert.equal(result.complete,false);assert(result.entries.some(x=>x.id===previous[1].id));
 assert(result.entries.some(x=>x.id.startsWith('gh:smsports:')));assert(!result.entries.some(x=>x.id===previous[3].id));
});
test('published combat event titles survive Hub without inventing a fighter pair or kickoff',async()=>{
 for(const key of ['smiptv','allrounder','smsports','dudetv']){
  const source=NEW_GITHUB_SOURCES.find(s=>s.key===key);
  const payload={smiptv:{channels:[{id:'ufc',name:'UFC 323',category:'live_sports',servers:[]}]},allrounder:{event:[{title:'UFC 323',category:'UFC',date:'22 Nov',start_time:'9 PM'}]},smsports:{matches:[{event_name:'UFC 323',Category:'UFC',eventInfo:{},streams:[]}]},dudetv:[{id:'ufc',title:'UFC 323',cat:'UFC',eventInfo:{eventName:'UFC 323'}}]}[key];
  const normalized=normalizeGithubDocument(source.repository,'fixture.json',payload);
  const entries=await githubCatalogEntries(source,[{path:'events.json',rows:normalized}],sha);
  assert.equal(entries[0].kind,'event');assert.equal(entries[0].event_meta.home_team,null);assert.equal(entries[0].event_meta.kickoff_at,null);
 }
});


test('retired Stream Hub highlights are excluded from cached snapshots during source outages',async()=>{
 const repositories=['darkbyteprojects/iptv_png',...HUB_GITHUB_SOURCES.map(x=>x.repository)];
 const previous=repositories.map((repository,i)=>({id:'scope-cache-'+i,kind:'channel',source_file:'channels.json',streams:[],event_meta:{source_repository:repository,source_revision:sha,catalog_schema_version:3,source_parser_version:repository==='sportlive18/NNN'?6:1}}));
 previous.push({id:'unused-hl',kind:'video',source_file:'provider_6/highlights.json',streams:[],event_meta:{source_repository:repositories[0],source_revision:sha,catalog_schema_version:3,source_parser_version:1}});
 const result=await fetchConnectedGithubCatalog({previous,fetcher:async address=>{
  assert(address.endsWith('/repository-trees.json'));
  return Response.json({fetched_at:new Date().toISOString(),repositories:Object.fromEntries(repositories.map((r,i)=>[r,i===0?{status:404}:{sha,truncated:false,tree:[]}]))});
 }});
 assert.equal(result.complete,false);
 assert.equal(result.entries.length,repositories.length);
 assert(!result.entries.some(row=>row.id==='unused-hl'));
});
test('NNN anchors TODAY to the export date and imports public native URLs',async()=>{
 const source=HUB_GITHUB_SOURCES.find(row=>row.key==='nnn');
 const snapshot=(date,time)=>normalizeGithubDocument(source.repository,'sports.json',{
  last_updated:date,matches:[{category:'Boxing',title:'Fight Night vs Fight Night',time,streams:[
   {name:'Public HLS',url},{name:'Protected',url:'https://cdn.example.org/private.mpd',key:'private'},
   {name:'Publisher player',formatted_url:'https://cdn.example.org/player'}]}]});
 const today=snapshot('02/12/2026, 10:30 PM','🔴 TODAY · 11:30 PM');
 assert.equal(today[0].id,snapshot('03/12/2026, 01:30 AM','02/12/2026 · 11:30 PM')[0].id);
 assert.notEqual(today[0].id,snapshot('03/12/2026, 01:30 AM','🔴 TODAY · 11:30 PM')[0].id);
 const [entry]=await githubCatalogEntries(source,[{path:'sports.json',rows:today}],sha);
 assert.equal(entry.kind,'event');assert.equal(entry.name,'Fight Night');
 assert.equal(entry.streams.length,1);assert.equal(entry.event_meta.source_civil_date,'2026-12-02');
 assert.equal(entry.event_meta.kickoff_at,null);assert.equal(entry.event_meta.home_team,null);
});

test('an unknown public GitHub repository can preview a mapped JSON and reach the fixture pipeline',async()=>{
 const {inspectGithubSource}=await import('../supabase/functions/_shared/github_source_mapping.mjs');
 const {repositoryMatchesFromHub}=await import('../supabase/functions/_shared/repository_from_hub.mjs');
 const repository='another-owner/sports-data';
 const payload=JSON.stringify({games:[{id:1,game:{name:'Arsenal vs Everton',sport:'Football',utc:'2026-12-06T19:00:00Z'},
  links:[{href:url},{href:'https://localhost/test.m3u8'}]}]});
 const blob={type:'blob',path:'feeds/events.json',size:Buffer.byteLength(payload),sha:createHash('sha1').update('blob '+Buffer.byteLength(payload)+'\0').update(payload).digest('hex')};
 const tree={sha,truncated:false,tree:[blob]};
 const fetcher=async address=>{
  if(address.endsWith('repository-trees.json'))return Response.json({fetched_at:new Date().toISOString(),repositories:{}});
  if(address.startsWith('https://api.github.com/'))return Response.json(tree);
  assert.equal(address,'https://raw.githubusercontent.com/'+repository+'/'+sha+'/'+blob.path);
  return new Response(payload);
 };
 const mapping={path:blob.path,rows:'games',title:'game.name',category:'game.sport',time:'game.utc',streams:'links',url:'href',id:'id'};
 const found=await inspectGithubSource({url:'https://github.com/'+repository,mapping},{fetcher});
 const entries=await githubCatalogEntries(found.source,found.docs,found.revision);
 assert.equal(entries[0].streams.length,1);
 const matches=await repositoryMatchesFromHub(entries,{repositories:[repository]});
 assert.equal(matches.entries[0].event_meta.home_team,'Arsenal');
 assert.equal(matches.entries[0].event_meta.away_team,'Everton');
 await assert.rejects(inspectGithubSource({url:'https://github.com.evil.invalid/'+repository},{fetcher}),/public GitHub/);
});

test('URL-only fixture discovery reads separate schedules, logos and published string DRM',async()=>{
 const {inspectGithubSource}=await import('../supabase/functions/_shared/github_source_mapping.mjs');
 const {repositoryMatchesFromHub}=await import('../supabase/functions/_shared/repository_from_hub.mjs');
 const repository='example-owner/fixtures',path='events.json';
 const logo='https://images.example.net/club.png';
 const pair='a'.repeat(32)+':'+'b'.repeat(32);
 const fixture={id:'1',team1:'Example Town',team2:'Other Town',league:'Football | DFB Pokal',
  date:'04/12/2026',time:'12:30 AM',logo1:logo,logo2:logo,
  streams:[{name:'DASH',url:'https://cdn.example.net/event.mpd',drm:pair},
   {name:'HLS',url:'https://cdn.example.net/event.m3u8',drm:'none'}]};
 const payload=JSON.stringify({events:[fixture,{...fixture,id:'2',team2:'Third Town',timezone:'+06:30'}]});
 const blob={type:'blob',path,size:Buffer.byteLength(payload),sha:createHash('sha1').update('blob '+Buffer.byteLength(payload)+'\0').update(payload).digest('hex')};
 const fetcher=async address=>{
  if(String(address).endsWith('repository-trees.json'))return Response.json({fetched_at:new Date().toISOString(),repositories:{}});
  if(String(address).startsWith('https://api.github.com/'))return Response.json({sha,truncated:false,tree:[blob]});
  assert.equal(address,'https://raw.githubusercontent.com/'+repository+'/'+sha+'/'+path);
  return new Response(payload);
 };
 const found=await inspectGithubSource({url:'https://github.com/'+repository+'?utm_source=chatgpt.com'},{fetcher});
 assert.equal(found.format,'json');
 assert.equal(found.mapping.rows,'events');
 const entries=await githubCatalogEntries(found.source,found.docs,found.revision);
 assert.equal(entries.length,2);
 assert.equal(entries[0].event_meta.home_logo_url,logo);
 assert.equal(entries[0].event_meta.away_logo_url,logo);
 assert.equal(entries[0].event_meta.source_time,'12:30 AM');
 assert.equal(entries[0].event_meta.source_civil_date,'2026-12-04');
 assert.equal(entries[0].event_meta.kickoff_at,null);
 assert.equal(entries[1].event_meta.kickoff_at,'2026-12-03T18:00:00.000Z');
 assert.deepEqual(entries[0].streams.map(line=>line.configuration_status),['configured','unverified']);
 const undated={...entries[0],event_meta:{...entries[0].event_meta,source_civil_date:null}};
 const previous=await repositoryMatchesFromHub([undated],{repositories:[repository]});
 const current=await repositoryMatchesFromHub(entries,{repositories:[repository],previous:previous.entries});
 assert.equal(current.entries.find(entry=>entry.event_meta.away_team==='Other Town').id,previous.entries[0].id);
});

test('mapping supports explicit logo fields and refuses ambiguous fixture arrays',async()=>{
 const {githubMapping,inferGithubMapping,mappedGithubRows}=await import('../supabase/functions/_shared/github_source_mapping.mjs');
 const first=[{team1:'Club A',team2:'Club B',sport:'Football',time:'14:30',date:'2026-12-04',
  art:{homePic:'https://images.example.net/home.png',awayPic:'https://images.example.net/away.png'}}];
 assert.equal(inferGithubMapping({events:first,matches:first},'events.json'),null);
 const mapping=githubMapping({path:'events.json',rows:'events',home:'team1',away:'team2',
  homeLogo:'art.homePic',awayLogo:'art.awayPic',category:'sport',time:'time'});
 const [row]=mappedGithubRows({events:first},mapping);
 assert.equal(row.eventInfo.teamAFlag,'https://images.example.net/home.png');
 assert.equal(row.eventInfo.teamBFlag,'https://images.example.net/away.png');
});

test('disabled origins are excluded even when their previous rows are cached',async()=>{
 const active=HUB_GITHUB_SOURCES.find(row=>row.key==='nnn');
 const disabled=HUB_GITHUB_SOURCES.find(row=>row.key==='cfy');
 const cached=row=>({id:row.key,kind:'event',streams:[],event_meta:{source_repository:row.repository,source_revision:sha,catalog_schema_version:3,source_parser_version:row.repository==='sportlive18/NNN'?6:1}});
 const result=await fetchConnectedGithubCatalog({
  settings:[{...active,enabled:true},{...disabled,enabled:false}],previous:[cached(active),cached(disabled)],
  fetcher:async address=>{
   assert(address.endsWith('repository-trees.json'));
   return Response.json({fetched_at:new Date().toISOString(),repositories:{[active.repository]:{sha,truncated:false,tree:[]}}});
  },
 });
 assert.deepEqual(result.entries.map(row=>row.id),['nnn']);
});


test('NNN keeps a clear HTTPS HLS line with its published Referer',async()=>{
 const source=HUB_GITHUB_SOURCES.find(row=>row.key==='nnn');
 const referer='https://player.example.org/show';
 const rows=normalizeGithubDocument(source.repository,'sports.json',{matches:[{
  category:'Mixed Martial Arts',title:'Fighter A vs Fighter B',time:'12/12/2026 · 8:00 PM',streams:[
   {name:'Clear HLS',url:url+'|User-Agent=ExamplePlayer&Referer='+encodeURIComponent(referer)},
   {name:'Unsupported credentials',url:url+'|Cookie=hidden'},
   {name:'Keyed MPD',url:'https://cdn.example.org/locked.mpd',key:'protected'},
   {name:'Non-HTTPS HLS',url:'http://cdn.example.org/stream.m3u8|Referer='+encodeURIComponent(referer)},
   {name:'Known relay',url:'http://193.47.62.41/hls/sample.m3u8|Origin=https%3A%2F%2Fplayer.example.org&User-Agent=Test'},

  ],
 }]});
 const [entry]=await githubCatalogEntries(source,[{path:'sports.json',rows}],sha);
 assert.equal(entry.streams.length,2);
 assert.deepEqual(entry.event_meta.source_line_notes.map(note=>note.label),
   ['Unsupported credentials','Keyed MPD','Non-HTTPS HLS']);
 assert.equal(entry.streams.length+entry.event_meta.source_line_notes.length,5);
 assert.equal(entry.streams[0].stream_url,url);
 assert.equal(entry.streams[0].referer,referer);
 assert.equal(entry.streams[0].stream_type,'hls');
 assert.equal(entry.event_meta.source_parser_version,6);
});

test('NNN and newly added GitHub feeds read complete ClearKey pairs on MPD links',async()=>{
 const {githubConfiguredSource,mappedGithubRows}=await import('../supabase/functions/_shared/github_source_mapping.mjs');
 const {repositoryMatchesFromHub}=await import('../supabase/functions/_shared/repository_from_hub.mjs');
 const endpoint='https://video.example.org/manifest.php';
 const kid='a'.repeat(32),key='b'.repeat(32);
 const nnn=HUB_GITHUB_SOURCES.find(row=>row.key==='nnn');
 const source=await githubConfiguredSource({repository:'example-owner/custom',format:'json'});
 const nnnRows=normalizeGithubDocument(nnn.repository,'sports.json',{matches:[{title:'Arsenal vs Everton',category:'Football',
  streams:[{name:'MPD',url:endpoint,type:'MPD',key:kid+':'+key},{name:'Incomplete',url:endpoint,type:'MPD',key:kid}]}]});
 const customRows=mappedGithubRows([{title:'Arsenal vs Everton',category:'Football',streams:[
  {name:'MPD',url:endpoint,type:'MPD',key_id:kid,key_data:key},
  {name:'Incomplete',url:'https://video.example.org/incomplete.mpd',type:'MPD',key_id:kid},
 ]}],{title:'title',category:'category',streams:'streams',url:'url'});
 for(const [provider,rows] of [[nnn,nnnRows],[source,customRows]]){
  const entries=await githubCatalogEntries(provider,[{path:'sports.json',rows}],sha);
  assert.equal(entries[0].streams.length,1);
  assert.equal(entries[0].streams[0].stream_url,endpoint);
  assert.equal(entries[0].streams[0].stream_type,'dash');
  assert.equal(entries[0].streams[0].key_id,kid);
  assert.equal(entries[0].streams[0].key_data,key);
  assert.equal(entries[0].event_meta.source_line_notes.length,1);
  const result=await repositoryMatchesFromHub(entries,{repositories:[provider.repository]});
  assert.equal(result.entries[0].streams[0].configuration_status,'configured');
 }
});

test('a mapped GitHub event preserves team logos and rejects private image URLs',async()=>{
 const {githubConfiguredSource,mappedGithubRows}=await import('../supabase/functions/_shared/github_source_mapping.mjs');
 const {repositoryMatchesFromHub}=await import('../supabase/functions/_shared/repository_from_hub.mjs');
 const source=await githubConfiguredSource({repository:'example-owner/logo-feed',format:'json'});
 const rows=mappedGithubRows([{
  title:'Arsenal vs Everton',category:'Football',
  teams:{a:{name:'Arsenal',badge:{url:'https://images.example.org/arsenal.png'}},b:{name:'Everton',logo:'https://images.example.org/everton.png'}},
  logo:'https://images.example.org/event.png',
 },{title:'Chelsea vs Liverpool',category:'Football',home_logo:'https://localhost/test.png'}],
 {title:'title',category:'category',home:'teams.a.name',away:'teams.b.name'});
 const entries=await githubCatalogEntries(source,[{path:'sports.json',rows}],sha);
 const first=entries.find(row=>row.name.startsWith('Arsenal'));
 assert.equal(first.image_url,'https://images.example.org/event.png');
 assert.equal(first.event_meta.home_logo_url,'https://images.example.org/arsenal.png');
 assert.equal(entries.find(row=>row.name.startsWith('Chelsea')).event_meta.home_logo_url,null);
 const repository=await repositoryMatchesFromHub(entries,{repositories:[source.repository]});
 assert.equal(repository.entries.find(row=>row.name.startsWith('Arsenal')).event_meta.away_logo_url,'https://images.example.org/everton.png');
});
