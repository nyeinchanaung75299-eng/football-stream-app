import {fetchDarkbyteCatalog,configuration,publicSourceUrl,sourceHash,isDarkbyteHighlightPath} from './darkbyte_catalog.mjs';
import {readRepositoryTrees} from './repository_trees.mjs';
import {darkbyteFixtureScopeVerified,scopedHubRevision} from './repository_snapshot_removals.mjs';
import {HUB_GITHUB_SOURCES,readGithubDocuments,publishedEventMeta,publishedClearKeyPair,hasPublishedDrm,isDeclaredDash} from './github_source_formats.mjs';
import {mpdIdentity} from './repository_mpd.mjs';
import {githubConfiguredSource,mappedGithubRows,publicGithubMedia} from './github_source_mapping.mjs';
import {combatEventsFromHub} from './combat_sports.mjs';
const legacy='darkbyteprojects/iptv_png';
const nnnRepository='sportlive18/NNN';
const githubParserVersion=repository=>repository===nnnRepository?6:7;
const BUILTIN_PARSER_VERSION=1; // B2-23 bump when builtin parsing changes
function currentSourceRow(row,repository,sha,managed){
 const meta=row.event_meta;
 return meta&&meta.source_revision===sha&&meta.catalog_schema_version===3&&!meta.source_partial_fresh&&
  (managed?meta.source_parser_version===githubParserVersion(repository)
          :meta.source_parser_version===BUILTIN_PARSER_VERSION);
}
const clean=x=>String(x??'').replace(/<[^>]*>/g,' ').replace(/[\u0000-\u001f\u007f]/g,' ').trim();
export async function githubCatalogEntries(source,documents,revision){
 const entries=new Map();
 const dynamic=source.key.startsWith('custom-');
 const managed=dynamic||source.repository===nnnRepository;
 for(const doc of documents)for(const row of doc.rows){
  if(row.visible===false||[false,0,'0'].includes(row.publish))continue;
  const meta=publishedEventMeta(row);
  const e=row.eventInfo||{},home=clean(meta.home_team),away=clean(meta.away_team);
  const kind=home&&away||e.eventName||e.startTime?'event':'channel',name=clean(home&&away?home+' vs '+away:row.title||row.name||e.eventName);
  if(!name)continue;
  const stable=String(row.id??[name,row.cat,e.startTime||''].join(':'));
  const id='gh:'+source.key+':'+(await sourceHash(kind+':'+stable)).slice(0,28);
  const entry=entries.get(id)||{id,provider:source.provider,kind,name:name.slice(0,120),category:clean(row.cat||row.category||'General TV').slice(0,80),
   source_file:doc.path,image_url:publicSourceUrl(row.image||row.logo||e.eventLogo,{httpsOnly:true})?.href||null,
   streams:[],unsupported_count:0,event_meta:{...meta,
    home_logo_url:publicSourceUrl(meta.home_logo_url,{httpsOnly:true})?.href||null,
    away_logo_url:publicSourceUrl(meta.away_logo_url,{httpsOnly:true})?.href||null,repositories:[source.repository],source_repository:source.repository,
    source_revision:revision,source_name:source.name,catalog_schema_version:3,
    source_parser_version:managed?githubParserVersion(source.repository):BUILTIN_PARSER_VERSION,
    ...(managed?{source_line_notes:[]}:{})}};
  const media=Array.isArray(row.resolved_streams)?row.resolved_streams:[];
  const notes=entry.event_meta.source_line_notes;
  if(notes){
   notes.push(...(row.source_line_notes||[]).slice(0,50)); if(notes.length>50)notes.length=50;
   entry.unsupported_count=notes.length;
  }else if(!media.length)entry.unsupported_count++;
  for(const line of media){
   if(line.visible===false||[false,0,'0'].includes(line.publish))continue;
   const pair=dynamic?publishedClearKeyPair(line):null;
   const url=dynamic?publicGithubMedia(line.link||line.url||line.stream_url,Boolean(pair)&&isDeclaredDash(line)):null;
   const usablePair=pair&&(isDeclaredDash(line)||/\.mpd(?:[?#]|$)/i.test(url||''))&&!line.license_url;
   const c=dynamic?(url&&(!hasPublishedDrm(line)||usablePair)
    ?configuration({link:url,...(usablePair?{api:pair}:{})}):null):configuration(line);
   if(!c){
    entry.unsupported_count++;
    notes?.push({label:clean(line.title||line.name||name).slice(0,100),reason:hasPublishedDrm(line)?'Needs DRM configuration':'Unsupported playback format'});
    continue;
   }
   const identity=JSON.stringify([mpdIdentity(c.stream_url),c.stream_type,c.referer,c.origin,c.key_id,c.key_data]);
   const lineId=(await sourceHash(identity)).slice(0,24);
   if(entry.streams.some(x=>x.id===lineId)){
    if(notes){notes.push({label:clean(line.title||line.name||name).slice(0,100),reason:'Same stream as another line'});entry.unsupported_count++;}
    continue;
   }
   if(entry.streams.length>=20)continue;
   entry.streams.push({...c,id:lineId,label:clean(line.title||line.name||name).slice(0,100),
    configuration_status:c.key_data?'configured':'unverified'});
  }
  entries.set(id,entry);
 }
 return [...entries.values()];
}
// Reuse each unchanged repository's persisted rows. A rotating sports feed must
// not cause hundreds of unchanged DudeTV channel JSONs to be fetched again.
/** @param {{ fetcher?: typeof fetch, revision?: any, previous?: any[], settings?: any, githubToken?: string }} [options] @returns {Promise<any>} */
export async function fetchConnectedGithubCatalog({fetcher=fetch,revision=null,previous=[],settings=null,githubToken}={}){
 // Highlights are intentionally outside the Stream Hub scope. Exclude old
 // highlight rows even when the associated source is temporarily unavailable.
 const retained=previous.filter(row=>!(row.event_meta?.source_repository===legacy&&row.kind==='video'&&isDarkbyteHighlightPath(row.source_file)));
 const scopeChanged=retained.length!==previous.length;
 previous=retained;
 const active=settings?.filter(row=>row.enabled);
 const repositories=active?active.map(row=>row.repository):[legacy,...HUB_GITHUB_SOURCES.map(x=>x.repository)];
 const extra=active?.map(row=>row.repository)||[];
 const managed=repo=>repo===nnnRepository||repo!==legacy&&!HUB_GITHUB_SOURCES.some(source=>source.repository===repo);
 const controller=new AbortController(),timer=setTimeout(()=>controller.abort(),55000);
 try{
  const trees=await readRepositoryTrees(repositories,{fetcher,signal:controller.signal,allowMissing:true,isolateFailures:true,additionalRepositories:extra,githubToken});
  const digest=await sourceHash('catalog-v6-viewer-combat:'+JSON.stringify(repositories.map((repo,i)=>[repo,trees[i]?.sha||'missing',managed(repo)?githubParserVersion(repo):BUILTIN_PARSER_VERSION])));
  let complete=trees.every(Boolean);
  let partialDarkbytePaths=[],darkbyteFixturesVerified=false,darkbyteEncryptedSkipped=0;
  const failedFiles=new Map();
  const failed=new Set(repositories.filter((_,i)=>!trees[i]));
  const previousByRepo=new Map(repositories.map(repo=>[repo,previous.filter(row=>row.event_meta?.source_repository===repo)])); // B3-41 index once
  const fresh=repositories.every((repo,i)=>{const saved=previousByRepo.get(repo);return saved.length&&saved.every(row=>currentSourceRow(row,repo,trees[i]?.sha,managed(repo)));});
  if(!scopeChanged&&complete&&fresh&&digest===revision)return {revision:digest,unchanged:true,complete:true,entries:[],missingRepositories:[],darkbyteFailedPaths:[],sourceResults:repositories.map(repository=>({repository,status:"ok",files:[]}))};
  // B2-42: global repository concurrency cap. Per-repo document reads
  // already fan out internally; running every repository at once could
  // exhaust the function budget and trigger relay-timeout retries.
  const batches=new Array(repositories.length);
  let nextRepository=0;
  const repositoryWorkers=Array.from(
    {length:Math.min(3,repositories.length)},async()=>{
    while(nextRepository<repositories.length){
     const index=nextRepository++;
     const repo=repositories[index];
     batches[index]=await (async()=>{
   const tree=trees[index],old=previousByRepo.get(repo)||[];
   if(!tree)return old;
   if(old.length&&old.every(row=>currentSourceRow(row,repo,tree.sha,managed(repo))))return old;
   try{if(repo===legacy){
    const snapshot=await fetchDarkbyteCatalog({fetcher,tree,includeHighlights:false,signal:controller.signal});
    darkbyteEncryptedSkipped=snapshot.encrypted_skipped_files||0;
    if(!snapshot.complete){
     complete=false;
     failed.add(repo);
     partialDarkbytePaths=snapshot.failed_paths;
     failedFiles.set(repo,partialDarkbytePaths);
     darkbyteFixturesVerified=darkbyteFixtureScopeVerified(tree,partialDarkbytePaths);
     console.warn('Darkbyte exports partially available',{failed_paths:partialDarkbytePaths});
    }
    const fresh=snapshot.entries.map(row=>({...row,event_meta:{...row.event_meta,repositories:[repo],source_repository:repo,source_revision:tree.sha,catalog_schema_version:3,source_parser_version:BUILTIN_PARSER_VERSION,source_partial_fresh:!snapshot.complete}}));
    const freshIds=new Set(fresh.map(row=>row.id));
    // A failed published file is not evidence of removal. Keep its entries
    // and their original revisions until that file can be read again.
    return snapshot.complete ? fresh : [...fresh,...old.filter(row=>partialDarkbytePaths.includes(row.source_file)&&!freshIds.has(row.id))
     .map(row=>({...row,event_meta:{...row.event_meta,source_partial_fresh:false}}))];
   }
   const configured=active?.find(row=>row.repository===repo);
   const source=configured?await githubConfiguredSource(configured):HUB_GITHUB_SOURCES.find(x=>x.repository===repo);
   const documents=await readGithubDocuments(repo,tree,{fetcher,signal:controller.signal,source,normalizeMapped:mappedGithubRows});
   return await githubCatalogEntries(source,documents,tree.sha);
   }catch(error){
    if(repo===legacy)darkbyteFixturesVerified=false;
    const mapped=active?.find(row=>row.repository===repo)?.mapping?.path;
    if(typeof mapped==='string')failedFiles.set(repo,[mapped]);
    console.warn('Published repository data failed',{repository:repo,code:error?.code||error?.name||'invalid_export'});
    complete=false;failed.add(repo);return old;
   }
     })();
    }
   });
  await Promise.all(repositoryWorkers);
  const snapshotRevision=partialDarkbytePaths.length?await sourceHash(digest+':'+partialDarkbytePaths.join(',')):digest;
  const entries=batches.flat();
  // Reuse the Admin grouping ID so imported events always take precedence.
  const combat=await combatEventsFromHub(entries.filter(row=>row.kind==='event'));
  const labels=new Map(combat.flatMap(group=>group.source_entries.map(id=>[id,{
   id:group.id,name:group.event_name,category:group.category_name,
  }])));
  for(const row of entries){
   if(labels.has(row.id))row.event_meta.viewer_combat=labels.get(row.id);
   else if(row.event_meta)delete row.event_meta.viewer_combat;
  }
  return {revision:scopedHubRevision(snapshotRevision,darkbyteFixturesVerified),unchanged:false,complete,entries,missingRepositories:repositories.filter(repo=>failed.has(repo)),darkbyteFailedPaths:partialDarkbytePaths,darkbyteEncryptedSkippedFiles:darkbyteEncryptedSkipped,
   sourceResults:repositories.map((repository,index)=>({
    repository,
    status:failed.has(repository)?repository===legacy&&partialDarkbytePaths.length?'partial':'failed':
     batches[index].length?'ok':'empty',
    files:failedFiles.get(repository)||[],
   }))};
 }finally{clearTimeout(timer);controller.abort();}
}
