import {publicSourceUrl,sourceHash} from './darkbyte_catalog.mjs';
import {HUB_GITHUB_SOURCES,readGithubDocuments,publishedClearKeyPair,isDeclaredDash,publishedEventMeta,publishedLogo,publishedTeamLogo} from './github_source_formats.mjs';
import {readRepositoryTrees,REPOSITORY_TREE_SOURCES} from './repository_trees.mjs';

const formats=new Set(HUB_GITHUB_SOURCES.map(source=>source.key));
const field=/^[A-Za-z0-9_-]{1,64}(?:\.[A-Za-z0-9_-]{1,64}){0,4}$/;
const file=/^(?:[A-Za-z0-9_-][A-Za-z0-9_.-]{0,80}\/){0,5}[A-Za-z0-9_-][A-Za-z0-9_.-]{0,80}\.json$/i;
const clean=(value,max=120)=>typeof value==='string'?value.replace(/[\u0000-\u001f\u007f]/g,' ').trim().slice(0,max):'';
export function githubRepository(value){
 const match=/^https:\/\/github\.com\/([A-Z0-9][A-Z0-9-]{0,38})\/([A-Z0-9_.-]{1,100})\/?$/i.exec(String(value||'').trim());
 if(!match||['.','..'].includes(match[2]))throw Error('Enter a public GitHub repository URL');
 const repository=match[2].replace(/\.git$/i,'');
 if(!repository||['.','..'].includes(repository))throw Error('Enter a public GitHub repository URL');
 return match[1]+'/'+repository;
}
export function githubMapping(value){
 const keys=['rows','title','home','away','category','time','streams','url','id'];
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
  const rawTime=clean(get(row,map.time||'__missing'),50);
  const date=/^\d{4}-\d\d-\d\dT.*(?:Z|[+-]\d\d:\d\d)$/i.test(rawTime)&&Number.isFinite(Date.parse(rawTime))?new Date(rawTime).toISOString():null;
  const rawStreams=map.streams?get(row,map.streams):map.url?get(row,map.url):[];
  const links=(Array.isArray(rawStreams)?rawStreams:[rawStreams]).slice(0,24);
  const resolved_streams=links.flatMap(candidate=>{
   const value=typeof candidate==='string'?candidate:map.url?get(candidate,map.url):null;
   const url=publicGithubMedia(value,isDeclaredDash(candidate)&&Boolean(publishedClearKeyPair(candidate)));
   const metadata=candidate&&typeof candidate==='object'?candidate:{};
   return url?[{...metadata,name:clean(metadata.name||metadata.title)||'Line',link:url}]:[];
  });
  const id=get(row,map.id||'__missing');
  const logos=publishedEventMeta(row);
  return [{id:typeof id==='string'||typeof id==='number'?String(id):JSON.stringify([title,rawTime]),title,cat:category,image:publishedLogo(row.image,row.logo,row.event_logo),
   eventInfo:{teamA:home,teamB:away,
    teamAFlag:mappedTeamLogo(row,map.home)||logos.home_logo_url,
    teamBFlag:mappedTeamLogo(row,map.away)||logos.away_logo_url,eventName:/football|soccer/i.test(category)?category:title,eventCat:category,
    startTime:date,sourceTime:rawTime},resolved_streams}];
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
 if(!format||format!=='json'&&!formats.has(format))throw Error('Map a JSON file to preview this repository');
 const source=await githubConfiguredSource({repository,format,mapping});
 const docs=await readGithubDocuments(repository,tree,{fetcher,signal,fixturesOnly:true,source,normalizeMapped:mappedGithubRows});
 return {repository,format,mapping,source,docs,revision:tree.sha};
}
