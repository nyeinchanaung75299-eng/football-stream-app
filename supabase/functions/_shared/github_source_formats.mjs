// Read only committed JSON exports. Never run publisher tools or token APIs.
export const NEW_GITHUB_SOURCES=[
 {repository:'nehalmahamuddev/SM-IPTV-Category-Playlists-Auto-Sync',key:'smiptv',provider:9,name:'SM IPTV'},
 {repository:'dilzyking/allrounderlive',key:'allrounder',provider:10,name:'Allrounder Live'},
 {repository:'sm-monirulislam/Upcoming-and-Live-Sports-Data',key:'smsports',provider:11,name:'SM Sports Data'},
 {repository:'mdjamsad9/dudetvapi',key:'dudetv',provider:12,name:'DudeTV'},
 {repository:'sportlive18/NNN',key:'nnn',provider:14,name:'SportLive18 NNN'},
];
export const LEGACY_GITHUB_SOURCES=[
 {repository:'Roshavarma/cfy',key:'cfy',provider:13,name:'CFY'},
];
export const HUB_GITHUB_SOURCES=[...NEW_GITHUB_SOURCES,...LEGACY_GITHUB_SOURCES];
const clean=x=>String(x??'').replace(/[\u0000-\u001f\u007f]/g,' ').trim();
const list=x=>Array.isArray(x)?x:[];
export function publishedLogo(...candidates){
 for(const value of candidates){
  const url=typeof value==='string'?value.trim():value?.url||value?.src;
  if(typeof url==='string'&&url.startsWith('https://'))return url;
 }
 return null;
}
export function publishedTeamLogo(team){
 return publishedLogo(team?.logo,team?.logo_url,team?.badge,team?.flag,team?.image);
}
export function publishedEventMeta(row){
 const e=row.eventInfo||{};
 const name=value=>clean(value&&typeof value==='object'?value.name:value);
 const utc=value=>{const text=clean(value).replace(/^(\d{4})\/(\d{2})\/(\d{2})/,'$1-$2-$3');
  const ms=/(?:Z|[+-]\d{2}:?\d{2})$/i.test(text)?Date.parse(text):NaN;return Number.isFinite(ms)?new Date(ms).toISOString():null;};
 return {home_team:name(row.teamA||e.teamA)||null,away_team:name(row.teamB||e.teamB)||null,
  home_logo_url:publishedLogo(row.home_logo_url,row.home_logo,row.homeLogo,row.logo1,e.home_logo_url,e.home_logo,e.homeLogo,
   e.teamAFlag,row.teamAFlag,row.teamALogo,publishedTeamLogo(row.teamA),publishedTeamLogo(e.teamA),
   publishedTeamLogo(row.home),publishedTeamLogo(e.home),publishedTeamLogo(row.home_team)),
  away_logo_url:publishedLogo(row.away_logo_url,row.away_logo,row.awayLogo,row.logo2,e.away_logo_url,e.away_logo,e.awayLogo,
   e.teamBFlag,row.teamBFlag,row.teamBLogo,publishedTeamLogo(row.teamB),publishedTeamLogo(e.teamB),
   publishedTeamLogo(row.away),publishedTeamLogo(e.away),publishedTeamLogo(row.away_team)),
  unclassified_sports:row.unclassified_sports===true,
  league:clean(e.eventName||row.eventName||row.event_name)||null,discipline:clean(e.discipline||row.discipline)||null,source_category:clean(e.eventCat||row.category||row.cat)||null,
  source_status:clean(row.status||row.channel_status)||null,source_time:clean(e.startTime||e.sourceTime||row.startTime||[row.date,row.time].filter(Boolean).join(' '))||null,
  kickoff_at:utc(e.startTime||row.startTime),end_at:utc(e.endTime||row.endTime),source_civil_date:e.sourceCivilDate||null};
}
export function publishedClearKeyPair(row){
 if(!row||typeof row!=='object')return null;
 const drm=row.drm||{};
 const id=row.kid||row.key_id||row.keyId||drm.kid||drm.key_id||drm.keyId;
 const data=row.key_data||row.keyData||drm.key||drm.key_data||drm.keyData||(id?row.key:null);
 const pair=id&&data?`${id}:${data}`:row.api||row.clearKey||row.key||(typeof drm==='string'?drm.trim():null);
 return typeof pair==='string'&&/^[a-f\d]{32}:[a-f\d]{32}$/i.test(pair)?pair.toLowerCase():null;
}
export function hasPublishedDrm(row){
 return Boolean(row?.key||row?.api||row?.clearKey||row?.kid||row?.key_id||row?.keyId||
  row?.key_data||row?.keyData||row?.drm&&!(typeof row.drm==='string'&&/^(?:none|null|false|0|n\/a|-)?$/i.test(row.drm.trim()))||row?.license_url||
  row?.drm_type&&row.drm_type.toLowerCase?.()!=='none');
}
export function isDeclaredDash(row){
 return /^(?:mpd|dash)$/i.test(row?.stream_type||row?.type||'');
}
function media(row){
 if(!row||typeof row!=='object')return null;
 return {...row,title:row.title||row.name||row.channel_name||'Line',
  link:row.link||row.stream_url||row.url,
  api:publishedClearKeyPair(row),
  referer:row.referer||row.headers?.Referer||row.headers?.referer,
  origin:row.origin||row.headers?.Origin||row.headers?.origin};
}
function event(row,eventInfo,streams,category){
 return {...row,eventInfo,cat:category||eventInfo.eventCat||row.cat||row.category,
  resolved_streams:streams.map(media).filter(Boolean)};
}
const nnnHttpOrigins=new Set(['193.47.62.41','193.47.62.44','193.47.62.55','193.47.62.59']);
function nnnLine(line){
 if(!line||typeof line.url!=='string')return null;
 const [url,headers,...extra]=line.url.split('|');
 let target;
 try{target=new URL(url.trim());}catch{return null;}
 if(extra.length||target.port||target.username||target.password||
    (target.protocol!=='https:'&&!(target.protocol==='http:'&&nnnHttpOrigins.has(target.hostname))))return null;
 const pair=publishedClearKeyPair(line);
 const dash=isDeclaredDash(line)||/\.mpd$/i.test(target.pathname);
 if(hasPublishedDrm(line)&&(!pair||!dash||target.protocol!=='https:'||line.license_url))return null;
 if(!pair&&!/\.(?:m3u8|mpd|mp4|flv)(?:\/|$)/i.test(target.pathname))return null;
 // Keep the supported playback headers and use the player's User-Agent.
 const result={name:clean(line.name),url:target.href,...(pair?{api:pair,type:'MPD'}:{})};
 for(const [key,value] of new URLSearchParams(headers)){
  const field=key.toLowerCase();
  if(field==='referer'||field==='referrer')result.referer=value;
  else if(field==='origin')result.origin=value;
  else if(field!=='user-agent')return null;
 }
 return result;
}
function nnnRejectedLine(line,index){
 const label=clean(line?.name).slice(0,100)||'Line '+(index+1);
 const protectedLine=hasPublishedDrm(line);
 return {label,reason:protectedLine?'Needs DRM configuration':'Unsupported playback format'};
}
export function normalizeGithubDocument(repository,path,payload,channels=new Map()){
 const source=HUB_GITHUB_SOURCES.find(x=>x.repository===repository);
 if(!source)throw Error('Unsupported connected GitHub source');
 if(source.key==='nnn'){
  if(!Array.isArray(payload?.matches))throw Error('Invalid SportLive18 NNN export');
  const civilDate=text=>{
   const match=/^(\d{2})\/(\d{2})\/(\d{4})\b/.exec(clean(text));
   if(!match)return null;
   const iso=match[3]+'-'+match[2]+'-'+match[1];
   const date=new Date(iso+'T00:00:00Z');
   return Number.isFinite(date.getTime())&&date.toISOString().startsWith(iso)?iso:null;
  };
  return payload.matches.filter(row=>clean(row?.title)&&clean(row?.category)).map(row=>{
   const title=clean(row.title),category=clean(row.category);
   const pair=title.split(/\s+vs\.?\s+/i),paired=pair.length===2&&pair[0].toLowerCase()!==pair[1].toLowerCase();
   const name=pair.length===2&&!paired?pair[0]:title;
   const sourceTime=clean(row.time),date=civilDate(sourceTime)||
    (/\bTODAY\b/i.test(sourceTime)?civilDate(payload.last_updated):null);
   const clock=sourceTime.match(/\b\d{1,2}:\d{2}\s*[AP]M\b/i)?.[0];
   // The publisher's civil times have no UTC offset. Anchor TODAY to the
   // export date so the same fixture keeps its ID after midnight.
   const id=JSON.stringify([category,name,date,clock||sourceTime]);
   const lines=[],source_line_notes=[];
   for(const [index,line] of list(row.streams).slice(0,40).entries()){
    const native=nnnLine(line);
    if(native)lines.push(native);
    else source_line_notes.push(nnnRejectedLine(line,index));
   }
   const logos=publishedEventMeta(row);
   return event({id,title:name,source_line_notes,image:publishedLogo(row.image,row.logo,row.event_logo)},
    {teamA:paired?pair[0]:null,teamB:paired?pair[1]:null,teamAFlag:logos.home_logo_url,teamBFlag:logos.away_logo_url,
    eventName:category.toLowerCase()==='football'?category:name,eventCat:category,
    sourceCivilDate:date,sourceTime:date&&clock?date+' '+clock:sourceTime},lines,category);
  });
 }
 if(source.key==='cfy'){
  if(payload?._m3u){
   const rows=[];let row;
   for(const raw of payload._m3u.split(/\r?\n/)){
    const line=raw.trim();
    if(line.startsWith('#EXTINF:'))row={title:line.slice(line.indexOf(',')+1),cat:line.match(/group-title="([^"]*)"/i)?.[1]||'Sports',image:line.match(/tvg-logo="([^"]*)"/i)?.[1]};
    else if(row&&/^#KODIPROP:.*license_key=/i.test(line))row.api=line.slice(line.indexOf('=')+1);
    else if(row&&/^#EXTVLCOPT:http-referr?er=/i.test(line))row.referer=line.slice(line.indexOf('=')+1);
    else if(row&&line&&!line.startsWith('#')){
     const pair=row.title.match(/^(.+?)\s+(?:vs\.?|v\.?|versus)\s+(.+?)(?:\s+[-•]\s+.+)?$/i);
     rows.push({...row,resolved_streams:[media({...row,link:line})],...(pair?{eventInfo:{teamA:pair[1],teamB:pair[2],eventName:row.cat,eventCat:row.cat}}:{})});row=null;
    }
   }
   return rows;
  }
  const rows=[];
  const visit=value=>{
   if(Array.isArray(value)){value.forEach(visit);return;}
   if(!value||typeof value!=='object')return;
   if(value.teamA&&value.teamB||value.eventInfo?.teamA&&value.eventInfo?.teamB){
    rows.push(event(value,value.eventInfo||{teamA:value.teamA?.name||value.teamA,teamB:value.teamB?.name||value.teamB,eventCat:value.category,eventName:value.eventName},
     [value.resolved_streams,value.streams,value.channels_data,value.formats].find(x=>Array.isArray(x)&&x.length)||[],value.cat||value.category));return;
   }
   if(value.title&&(value.link||value.stream_url||value.url)){rows.push({...value,resolved_streams:[media(value)]});return;}
   Object.values(value).filter(x=>x&&typeof x==='object').forEach(visit);
  };visit(payload);return rows;
 }
 if(source.key==='smiptv'){
  if(!Array.isArray(payload?.channels))throw Error('Invalid SM IPTV channel export');
  return payload.channels.map(row=>{
   const title=clean(row.name),streams=list(row.servers).map(media).filter(Boolean);
   const match=title.replace(/^\[live\]\s*/i,'').match(/^(.+?)\s+(?:vs\.?|v\.?|versus)\s+(.+?)(?:\s+[-•]\s+.+)?$/i);
   return {...row,title,image:row.logo,cat:row.category,resolved_streams:streams,
    ...(/live.?sports/i.test(row.category)?(match?{eventInfo:{teamA:match[1],teamB:match[2],eventName:'Live Sports'},unclassified_sports:true}:/\bufc\b|\bmma\b|\bboxing\b|one championship/i.test(title)?{eventInfo:{eventName:title,eventCat:row.category}}:{}):{})};
  });
 }
 if(source.key==='allrounder'){
  if(!Array.isArray(payload)) {
   const items=payload?.matches||payload?.event;
   if(!Array.isArray(items))throw Error('Invalid Allrounder export');
   return items.map(row=>{
    const title=clean(row.title||row.name),pair=title.match(/^(.+?)\s+(?:vs\.?|v\.?|versus)\s+(.+)$/i);
    const rawTime=[row.date,row.time||row.start_time].filter(Boolean).join(' ');
    return event({...row,id:row.match_id||row.id,title}, {eventName:row.league||title,eventCat:row.sport||row.category,teamA:pair?.[1],teamB:pair?.[2],sourceTime:rawTime},list(row.servers).filter(x=>typeof x==='object'),row.sport||row.category);
   });
  }
  return payload.map(row=>event(row,{...row.event,eventCat:row.event?.category||row.cat,
   eventName:row.event?.name||row.title,startTime:row.event?.startTimeUTC,endTime:row.event?.endTimeUTC},list(row.dashStreams),row.cat));
 }
 if(source.key==='smsports'){
  if(!Array.isArray(payload?.matches))throw Error('Invalid SM Sports export');
  return payload.matches.map(row=>{
   const raw=row.eventInfo?.startTime||'',date=raw.match(/^(\d{2})\/(\d{2})\/(\d{4})\b/);
   const civil=date?`${date[3]}-${date[2]}-${date[1]}`:null;
   return event({...row,title:row.event_name},
    {...row.eventInfo,eventName:row.eventInfo?.eventName||row.event_name,eventCat:row.Category,sourceCivilDate:civil,sourceTime:raw},list(row.streams),row.Category);
  });
 }
 if(!Array.isArray(payload))throw Error('Invalid DudeTV export');
 return payload.map(row=>{
  const decoded=row.decoded_channels||channels.get(String(row.id));
  const streams=list(decoded).length?list(decoded):list(row.formats).filter(x=>x&&typeof x==='object');
  return event(row,row.eventInfo||{},streams,row.cat);
 });
}
export async function readGithubDocuments(repository,tree,{fetcher=fetch,signal,fixturesOnly=false,source:configured,normalizeMapped}={}){
 const source=configured||HUB_GITHUB_SOURCES.find(x=>x.repository===repository);
 const format=source?.format||source?.key;
 if(!source||!tree||tree.truncated||!/^[a-f\d]{40}$/.test(tree.sha||''))throw Error('Invalid source tree');
 const blobs=new Map(tree.tree.filter(x=>x.type==='blob').map(x=>[x.path,x]));
 const patterns={nnn:/^sports\.json$/,smiptv:/^output\/channels\.json$/,
  allrounder:/^api\/(?:football|cricket|world-sports|today-events|event)\.json$/,
  smsports:/^Sports_data\.json$/,
  dudetv:/^public_decrypted\/(?:events_with_channels\.json|cats\/[\w-]+\.json)$/,
  cfy:/^api\/events\.json$/};
 const paths=[...blobs.keys()].filter(path=>(format==='json'?path===source.mapping.path:patterns[format].test(path))&&(!fixturesOnly||format!=='dudetv'||path.endsWith('/events_with_channels.json'))).sort();
 const required={smiptv:'output/channels.json',allrounder:'api/football.json',smsports:'Sports_data.json',dudetv:'public_decrypted/events_with_channels.json'};
 if(!paths.length||required[format]&&!paths.includes(required[format]))throw Error('Required published export missing');
 const data=new Map();let total=0;
 async function load(files){
  if(files.length>550)throw Error('Source file budget exceeded');
  let cursor=0;
  await Promise.all(Array.from({length:8},async()=>{while(cursor<files.length){
   const path=files[cursor++],blob=blobs.get(path);
   if(!blob||blob.size>3*1024*1024)throw Error('Source file exceeds budget');
   const response=await fetcher(`https://raw.githubusercontent.com/${repository}/${tree.sha}/${path}`,{redirect:'error',signal});
   if(!response.ok){await response.body?.cancel();throw Error('Published source file unavailable');}
   const reader=response.body.getReader(),chunks=[];let size=0;
   try{while(true){const {value,done}=await reader.read();if(done)break;size+=value.length;total+=value.length;
    if(size>3*1024*1024||total>16*1024*1024)throw Error('Source data exceeds budget');chunks.push(value);}}
   finally{await reader.cancel().catch(()=>{});}
   const bytes=new Uint8Array(size);let at=0;for(const chunk of chunks){bytes.set(chunk,at);at+=chunk.length;}
   const header=new TextEncoder().encode('blob '+size+'\0'),gitBlob=new Uint8Array(header.length+size);gitBlob.set(header);gitBlob.set(bytes,header.length);
   const digest=[...new Uint8Array(await crypto.subtle.digest('SHA-1',gitBlob))].map(x=>x.toString(16).padStart(2,'0')).join('');
   if(digest!==blob.sha)throw Error('Published source blob verification failed');
   const text=new TextDecoder().decode(bytes);
   data.set(path,text.trimStart().startsWith('#EXTM3U')?{_m3u:text}:JSON.parse(text));
  }}));
 }
 await load(paths);
 const channels=new Map();
 if(format==='dudetv'&&!fixturesOnly){
  const ids=new Set(paths.filter(p=>p.includes('/cats/')).flatMap(p=>list(data.get(p))).map(row=>String(row.id)).filter(id=>/^[a-zA-Z0-9_-]{1,64}$/.test(id)));
  const channelPaths=[...ids].map(id=>'public_decrypted/channels/'+id+'.json').filter(path=>blobs.has(path));
  await load(channelPaths);
  for(const path of channelPaths)channels.set(path.split('/').pop().replace('.json',''),data.get(path));
 }
 return paths.map(path=>({path,rows:format==='json'?normalizeMapped(data.get(path),source.mapping):normalizeGithubDocument(HUB_GITHUB_SOURCES.find(item=>item.key===format).repository,path,data.get(path),channels)}));
}
