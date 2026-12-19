import {publicSourceUrl,sourceHash} from './darkbyte_catalog.mjs';
import {HUB_GITHUB_SOURCES,readGithubDocuments,publishedClearKeyPair,isDeclaredDash,publishedEventMeta,publishedLogo,publishedTeamLogo} from './github_source_formats.mjs';
import {readRepositoryTrees,REPOSITORY_TREE_SOURCES} from './repository_trees.mjs';

const formats=new Set(HUB_GITHUB_SOURCES.map(source=>source.key));
const field=/^[A-Za-z0-9_-]{1,64}(?:\.[A-Za-z0-9_-]{1,64}){0,4}$/;
const file=/^(?:[A-Za-z0-9_-][A-Za-z0-9_.-]{0,80}\/){0,5}[A-Za-z0-9_-][A-Za-z0-9_.-]{0,80}\.json$/i;
const clean=(value,max=120)=>typeof value==='string'?value.replace(/[\u0000-\u001f\u007f]/g,' ').trim().slice(0,max):'';
export function githubRepository(value){
 const match=/^https:\/\/github\.com\/([A-Z0-9][A-Z0-9-]{0,38})\/([A-Z0-9_.-]{1,100})\/?$/i.exec(String(value||'').trim().split(/[?#]/,1)[0]);
 if(!match||['.','..'].includes(match[2]))throw Error('Enter a public GitHub repository URL');
 const repository=match[2].replace(/\.git$/i,'');
 if(!repository||['.','..'].includes(repository))throw Error('Enter a public GitHub repository URL');
 return match[1]+'/'+repository;
}
export function githubMapping(value){
 const keys=['rows','title','home','away','category','time','date','timezone','homeLogo','awayLogo','streams','url','id'];
 if(!value||typeof value.path!=='string'||!file.test(value.path))throw Error('Enter a JSON file path');
 const map={path:value.path};
 for(const key of keys){
  if(!value[key])continue;
  if(typeof value[key]!=='string'||!field.test(value[key]))throw Error('Invalid field path');
  map[key]=value[key];
 }
 if(!map.title&&!(map.home&&map.away))throw Error('Map a title or both team fields');
 return map;
}
function mappedTeamLogo(row,path){
 if(!path)return null;
 const segments=path.split('.');
 const field=get(row,path);
 const parent=segments.length>1?get(row,segments.slice(0,-1).join('.')):null;
 return publishedTeamLogo(field)||publishedTeamLogo(parent);
}
function get(value,path){
 for(const key of (path||'').split('.').filter(Boolean)){
  if(!value||typeof value!=='object'||!Object.hasOwn(value,key))return undefined;
  value=value[key];
 }
 return value;
}
function civilDate(value) {
 const text=clean(value,40);
 const ymd=/^(\d{4})[-/](\d{2})[-/](\d{2})$/.exec(text);
 const dmy=/^(\d{2})[/-](\d{2})[/-](\d{4})$/.exec(text);
 const date=ymd?ymd.slice(1).join('-'):dmy?[dmy[3],dmy[2],dmy[1]].join('-'):null;
 if(!date)return null;
 const parsed=new Date(date);
 return Number.isFinite(+parsed)&&parsed.toISOString().slice(0,10)===date?date:null;
}
function mappedSchedule(row,map) {
 const rawTime=clean(get(row,map.time||'time'),80);
 const publishedDate=clean(get(row,map.date||'date'),40);
 const date=civilDate(publishedDate);
 if(/^\d{4}-\d\d-\d\dT.*(?:Z|[+-]\d\d:\d\d)$/i.test(rawTime)&&Number.isFinite(Date.parse(rawTime))){
  return {kickoff:new Date(rawTime).toISOString(),date,rawTime};
 }
 const clock=/^(\d{1,2}):([0-5]\d)(?::([0-5]\d))?(?:\s*(AM|PM))?\s*(Z|UTC|GMT|[+-]\d{2}:?\d{2})?$/i.exec(rawTime);
 const zone=(clock?.[5]||clean(get(row,map.timezone||'timezone'),12)).toUpperCase();
 let kickoff=null;
 if(date&&clock&&/^(?:Z|UTC|GMT|[+-](?:0\d|1[0-4]):?[0-5]\d)$/.test(zone)){
  const hour=Number(clock[1]),meridiem=clock[4]?.toUpperCase();
  if(meridiem ? hour>=1&&hour<=12 : hour<=23){
   const hh=meridiem?hour%12+(meridiem==='PM'?12:0):hour;
   const stamp=date+'T'+String(hh).padStart(2,'0')+':'+clock[2]+':'+(clock[3]||'00')+
    (/^(?:Z|UTC|GMT)$/.test(zone)?'Z':zone.replace(/^([+-]\d{2})(\d{2})$/,'$1:$2'));
   if(Number.isFinite(Date.parse(stamp)))kickoff=new Date(stamp).toISOString();
  }
 }
 return {kickoff,date,rawTime:date?rawTime:[publishedDate,rawTime].filter(Boolean).join(' ')};
}
const mappingFields={
 title:['title','name','match','event_name','eventInfo.eventName','game.name'],
 home:['home_team.name','home.name','team1.name','teamA.name','home_team','home','team1','teamA','eventInfo.teamA','teams.home.name'],
 away:['away_team.name','away.name','team2.name','teamB.name','away_team','away','team2','teamB','eventInfo.teamB','teams.away.name'],
 category:['category','sport','league','cat','eventInfo.eventCat','game.sport'],
 time:['kickoff_at','kickoff','start_time','startTime','eventInfo.startTime','game.utc','time'],
 date:['date','match_date','event_date'],
 timezone:['timezone','time_zone','utc_offset'],
 homeLogo:['home_logo_url','home_logo','homeLogo','logo1','team1.logo','home.logo','eventInfo.teamAFlag'],
 awayLogo:['away_logo_url','away_logo','awayLogo','logo2','team2.logo','away.logo','eventInfo.teamBFlag'],
 id:['id','event_id','match_id'],
};
const pickField=(rows,fields,valid)=>fields.find(path=>rows.some(row=>valid(get(row,path))));
const nonempty=value=>typeof value==='string'&&value.trim().length>0;
export function inferGithubMapping(payload,path){
 const roots=['','events','matches','fixtures','games','data','data.events','data.matches','data.fixtures','data.games','results','items'];
 const candidates=[];
 for(const rows of roots){
  const items=get(payload,rows);
  if(!Array.isArray(items)||!items.length||items.length>2000)continue;
  const sample=items.slice(0,24).filter(row=>row&&typeof row==='object'&&!Array.isArray(row));
  const map={path,...(rows?{rows}:{})};
  for(const [field,aliases] of Object.entries(mappingFields)){
   const chosen=pickField(sample,aliases,field==='id'?value=>nonempty(value)||typeof value==='number':nonempty);
   if(chosen)map[field]=chosen;
  }
  if(!sample.length||!map.title&&!(map.home&&map.away))continue;
  map.streams=pickField(sample,['streams','links','sources','formats','stream_links','channels_data'],Array.isArray);
  const lines=map.streams?sample.flatMap(row=>{
   const value=get(row,map.streams);return Array.isArray(value)?value.slice(0,4):[];
  }):sample;
  map.url=pickField(lines,['url','stream_url','link','href','src','file'],nonempty);
  const score=Number(Boolean(map.home&&map.away))*4+Number(Boolean(map.streams||map.url))*2+
   Number(Boolean(map.time||map.date))+Number(Boolean(map.category));
  // A title alone can describe articles or a playlist as easily as a fixture.
  if(score>=3)candidates.push({mapping:githubMapping(map),score});
 }
 candidates.sort((a,b)=>b.score-a.score);
 return candidates[0]&&candidates[0].score!==candidates[1]?.score?candidates[0].mapping:null;
}
export function mappedGithubRows(payload,map){
 const raw=get(payload,map.rows);
 if(!Array.isArray(raw)||raw.length>2000)throw Error('Mapped events must be an array of at most 2000');
 return raw.flatMap(row=>{
  let home=clean(get(row,map.home||'__missing')),away=clean(get(row,map.away||'__missing'));
  const title=clean(get(row,map.title||'__missing'))||(home&&away?home+' vs '+away:'');
  if(!title)return [];
  const category=clean(get(row,map.category||'__missing'),80)||'Sports';
  if(!home&&!away&&/football|soccer/i.test(category)){
   const pair=/^(.+?)\s+(?:vs\.?|versus)\s+(.+)$/i.exec(title);
   if(pair){home=pair[1];away=pair[2];}
  }
  const schedule=mappedSchedule(row,map);
  const rawStreams=map.streams?get(row,map.streams):map.url?get(row,map.url):[];
  const links=(Array.isArray(rawStreams)?rawStreams:[rawStreams]).slice(0,24);
  const source_line_notes=[];
  const resolved_streams=links.flatMap(candidate=>{
   const value=typeof candidate==='string'?candidate:get(candidate,map.url)||candidate?.url||candidate?.stream_url||candidate?.link||candidate?.href;
   const url=publicGithubMedia(value,isDeclaredDash(candidate)&&Boolean(publishedClearKeyPair(candidate)));
   const metadata=candidate&&typeof candidate==='object'?candidate:{};
   const name=clean(metadata.name||metadata.title)||'Line';
   if(url)return [{...metadata,name,link:url}];
   if(value)source_line_notes.push({label:name,reason:'Unsupported playback format'});
   return [];
  });
  const id=get(row,map.id||'__missing');
  const logos=publishedEventMeta(row);
  return [{id:typeof id==='string'||typeof id==='number'?String(id):JSON.stringify([title,clean(get(row,map.time||'__missing'),50)]),title,cat:category,image:publishedLogo(row.image,row.logo,row.event_logo),
   eventInfo:{teamA:home,teamB:away,
    teamAFlag:publishedLogo(get(row,map.homeLogo))||mappedTeamLogo(row,map.home)||logos.home_logo_url,
    teamBFlag:publishedLogo(get(row,map.awayLogo))||mappedTeamLogo(row,map.away)||logos.away_logo_url,eventName:/football|soccer/i.test(category)?category:title,eventCat:category,
    startTime:schedule.kickoff,sourceTime:schedule.rawTime,sourceCivilDate:schedule.date},resolved_streams,source_line_notes}];
 });
}
export function publicGithubMedia(value,allowDashEndpoint=false){
 const url=typeof value==='string'&&!value.includes('|')?publicSourceUrl(value,{httpsOnly:true}):null;
 return url&&!url.port&&url.hostname.includes('.')&&!/^\d+(?:\.\d+){3}$/.test(url.hostname)
  &&(allowDashEndpoint||/\.(?:m3u8|mpd|mp4|flv)$/i.test(url.pathname))?url.href:null;
}
export async function githubConfiguredSource(row){
 const builtin=HUB_GITHUB_SOURCES.find(item=>item.repository===row.repository);
 return builtin||{repository:row.repository,key:'custom-'+(await sourceHash(row.repository.toLowerCase())).slice(0,16),
  provider:15,name:row.repository,format:row.format,mapping:row.mapping};
}
/**
 * @param {any} body
 * @param {{ fetcher?: typeof fetch, githubToken?: string }} [options]
 * @returns {Promise<any>}
 */
export async function inspectGithubSource(body,{fetcher=fetch,githubToken}={}){
 const requested=githubRepository(body.url);
 if(REPOSITORY_TREE_SOURCES.some(repo=>repo.toLowerCase()===requested.toLowerCase()))throw Error('This repository is already listed');
 const repository=requested.toLowerCase();
 const mapping=body.mapping?githubMapping(body.mapping):null;
 const signal=AbortSignal.timeout(15000);
 const [tree]=await readRepositoryTrees([repository],{fetcher,signal,additionalRepositories:[repository],githubToken});
 const paths=new Set(tree.tree.map(row=>row.path));
 const format=mapping?'json':paths.has('sports.json')?'nnn':paths.has('Sports_data.json')?'smsports':
  paths.has('api/football.json')?'allrounder':paths.has('output/channels.json')?'smiptv':
  paths.has('public_decrypted/events_with_channels.json')?'dudetv':paths.has('api/events.json')?'cfy':null;
 if(format&&formats.has(format)){
  const source=await githubConfiguredSource({repository,format,mapping});
  const docs=await readGithubDocuments(repository,tree,{fetcher,signal,fixturesOnly:true,source,normalizeMapped:mappedGithubRows}).catch(()=>[]);
  if(docs.some(doc=>doc.rows.length))return {repository,format,mapping,source,docs,revision:tree.sha};
 }
 if(!mapping){
  const rank=path=>/^(?:events|matches|fixtures|games)\.json$/i.test(path)?0:
   /(?:events?|matches|fixtures|games|sports|schedule)/i.test(path)?1:2;
  const candidates=tree.tree.filter(blob=>blob.type==='blob'&&file.test(blob.path)&&blob.size<=3*1024*1024)
   .map(blob=>blob.path).sort((a,b)=>rank(a)-rank(b)||a.localeCompare(b)).slice(0,6);
  let selected;
  for(const path of candidates){
   if(signal.aborted||selected&&rank(path)>rank(selected.mapping.path))break;
   let inferred;
   const source=await githubConfiguredSource({repository,format:'json',mapping:{path}});
   const docs=await readGithubDocuments(repository,tree,{fetcher,signal,fixturesOnly:true,source,normalizeMapped:payload=>{
    inferred=inferGithubMapping(payload,path);
    return inferred?mappedGithubRows(payload,inferred):[];
   }}).catch(()=>[]);
   if(!inferred||!docs.some(doc=>doc.rows.length))continue;
   if(selected){
    selected=null;
    break;
   }
   selected={repository,format:'json',mapping:inferred,source:{...source,mapping:inferred},docs,revision:tree.sha};
  }
  if(selected)return selected;
  throw Object.assign(Error('Map a JSON file to preview this repository'),{code:'github_mapping_required',suggestedPath:candidates[0]});
 }
 const source=await githubConfiguredSource({repository,format,mapping});
 const docs=await readGithubDocuments(repository,tree,{fetcher,signal,fixturesOnly:true,source,normalizeMapped:mappedGithubRows});
 return {repository,format,mapping,source,docs,revision:tree.sha};
}
