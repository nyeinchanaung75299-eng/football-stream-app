import { verifyAdminSession } from "../_shared/admin_session.mjs";
import {githubMapping,githubRepository,inspectGithubSource} from '../_shared/github_source_mapping.mjs';
import {confirmedRepositoryRemovals,unobservedRepositoryEntries,repositoryFixtureScope} from '../_shared/repository_snapshot_removals.mjs';
import "jsr:@supabase/functions-js/edge-runtime.d.ts";

// Provided by the Supabase Edge Runtime; not in the JSR type package.
declare const EdgeRuntime: { waitUntil(promise: Promise<unknown>): void };
import {createClient} from "jsr:@supabase/supabase-js@2.49.1";
import {sourceHash} from "../_shared/darkbyte_catalog.mjs";
import {fetchConnectedGithubCatalog,githubCatalogEntries} from '../_shared/connected_github_catalog.mjs';
import {reconcilePriorRepositoryFixtures,repositoryMatchesFromHub} from '../_shared/repository_from_hub.mjs';
import {combatClassification,combatEventsFromHub,combatMatchesQuery} from '../_shared/combat_sports.mjs';
import {fetchLiveTvSports,sportsNeedsDrm} from "../_shared/livetv_sports.mjs";
import {preserveRepositoryMatchLines} from '../_shared/repository_matches.mjs';
import {repositoryChannelUpdates,publicRepositoryUpdate} from '../_shared/repository_updates.mjs';
import {collectLive2Mpds} from '../_shared/repository_mpd_sync.mjs';
import {readLimitedText} from '../_shared/limited_body.mjs';
import {secretAttemptAllowed,noteSecretFailure} from '../_shared/secret_compare.mjs';
import {allowRate} from '../_shared/rate_limit.mjs';

const cors={"Access-Control-Allow-Origin":"*","Access-Control-Allow-Headers":"authorization,apikey,content-type,x-client-info"};
const json=(body:unknown,status=200)=>Response.json(body,{status,headers:{...cors,"Cache-Control":"no-store"}});
const stateColumns="id,enabled,revision,last_checked_at,last_success_at,status,entry_count,unavailable_repositories,unavailable_source_files,catalog_schema_version";
const check=async(query:any)=>{const {data,error}=await query;if(error){const failure:any=new Error("Channel source operation failed");failure.code=error.code;throw failure;}return data;};
// B2-07: paginate deterministically to exhaustion within a total budget;
// overflow is an explicit failure (saved data kept), never a silent
// partial snapshot treated as complete.
async function readAllPages(build:any,{pageSize=1000,maxRows=20000,label='catalog'}={}){
 const rows:any[]=[];
 const deadline=Date.now()+45000; // B3-31 total deadline
 for(let offset=0;;offset+=pageSize){
  if(Date.now()>deadline)throw new Error(label+' deadline exceeded; partial data not committed');
  if(offset>=maxRows){
   const extra=await check(build().range(offset,offset));
   if(extra.length)throw new Error(label+' exceeds sync budget; partial data not committed');
   break;
  }
  const page=await check(build().range(offset,Math.min(offset+pageSize,maxRows)-1));
  rows.push(...page);
  if(page.length<pageSize)break;
 }
 return rows;
}
async function readStreamHub(client:any){
 // A scheduled refresh can commit between pages. Retry once with a fresh snapshot.
 for(let attempt=0;attempt<2;attempt++){
  const state=await check(client.from('channel_source_state').select(stateColumns).eq('id','darkbyte').single());
  if(state.catalog_schema_version!==3)throw Error('Stream Hub snapshot update required');
  const entries=await readAllPages(()=>client.from('channel_source_catalog')
    .select('id,provider,kind,name,category,image_url,source_file,streams,event_meta')
    .eq('source_id','darkbyte').eq('kind','event').eq('is_present',true).order('id'),
    {label:'Stream Hub catalogue'});
  const after=await check(client.from('channel_source_state').select('last_checked_at').eq('id','darkbyte').single());
  if(state.last_checked_at===after.last_checked_at)return {entries,state};
 }
 throw Error('Stream Hub changed during read; retry');
}
// Combat catalogue reads must stay fast: reading every hub event row with
// its streams payload (up to 20k rows) on each search/filter/page request
// exceeded the Admin gateway route timeout and left the screen spinning.
// Read light rows first, classify, then fetch streams only for combat ids,
// and reuse the grouped result briefly per hub revision.
let combatCache:{key:string,at:number,groups:any[],state:any}|null=null;
async function readCombatGroups(client:any){
 // A scheduled refresh can commit between pages; retry once fresh.
 for(let attempt=0;attempt<2;attempt++){
 const state=await check(client.from('channel_source_state').select(stateColumns).eq('id','darkbyte').single());
 if(state.catalog_schema_version!==3)throw Error('Stream Hub snapshot update required');
 const key=[state.revision,state.last_checked_at,state.entry_count].join('|');
 if(combatCache&&combatCache.key===key&&Date.now()-combatCache.at<60000)return {...combatCache,state};
 const light=await readAllPages(()=>client.from('channel_source_catalog')
   .select('id,provider,kind,name,category,event_meta')
   .eq('source_id','darkbyte').eq('kind','event').eq('is_present',true).order('id'),
  {label:'Combat catalogue'});
 const after=await check(client.from('channel_source_state').select('last_checked_at').eq('id','darkbyte').single());
 if(state.last_checked_at!==after.last_checked_at)continue;
 const combatRows=light.filter((row:any)=>combatClassification({...(row.event_meta||{}),name:row.name}));
 const streamsById=new Map<string,any>();
 for(let i=0;i<combatRows.length;i+=200){
  const ids=combatRows.slice(i,i+200).map((row:any)=>row.id);
  const rows=await check(client.from('channel_source_catalog').select('id,streams').in('id',ids));
  for(const row of rows)streamsById.set(row.id,row.streams);
 }
 const entries=combatRows.map((row:any)=>({...row,streams:streamsById.get(row.id)||[]}));
 const groups=await combatEventsFromHub(entries);
 combatCache={key,at:Date.now(),groups,state};
 return combatCache;
 }
 throw Error('Stream Hub changed during read; retry');
}
function same(a:string,b:string){if(a.length!==b.length)return false;let n=0;for(let i=0;i<a.length;i++)n|=a.charCodeAt(i)^b.charCodeAt(i);return n===0;}
async function access(req:Request,client:any){
 const pulse=req.headers.get("x-nca-channel-source-key");
 if(pulse){
  if(!/^[a-f\d]{64}$/i.test(pulse))return null;
  const row=await check(client.from("channel_source_sync_auth").select("secret_sha256").eq("id",1).maybeSingle());
  return row&&same(await sourceHash(pulse),row.secret_sha256)?"scheduler":null;
 }
 const auth=req.headers.get("authorization")||"";
 if(!/^Bearer \S+$/.test(auth))return null;
 const verified=await verifyAdminSession({authorization:auth,
  base:Deno.env.get("SUPABASE_URL"),key:Deno.env.get("SUPABASE_ANON_KEY")||Deno.env.get("SUPABASE_PUBLISHABLE_KEY")});
 return verified.ok?(verified.actorId||"admin"):null;
}
function githubToken(){return Deno.env.get('GITHUB_SOURCE_TOKEN')?.trim()||undefined;}
async function synchronize(client:any,force:boolean,source:string){
 const begun=await check(client.rpc("begin_connected_channel_source_sync",{p_source:source,p_force:force}));
 if(begun.skipped||begun.busy)return {ok:true,...begun};
 let stage='snapshot';
 try{
  if(source==='repository-imports'){
   const imported=await readAllPages(()=>client.from('channel_repository_imports')
    .select('repository,source_file,metadata,channel_lines(stream_url,referer,origin,key_id,key_data,configuration_status,channels(name))')
    .order('fingerprint'),{maxRows:10000,label:'Repository imports'});
   const snapshot=await repositoryChannelUpdates(imported);
   const result=await check(client.rpc('refresh_available_repository_channel_imports',{
    p_entries:snapshot.entries,p_unavailable_repositories:snapshot.missingRepositories,
   }));
   // Verified rotations can make previously different saved lines identical.
   // Reuse the existing ownership-aware merge so references keep working.
   const merged=result.updated_lines>0?await check(client.rpc('deduplicate_exact_channel_lines')):{};
   const checkedAt=new Date().toISOString();
   const stateUpdated=await check(client.from('channel_source_state').update({revision:snapshot.revision,last_checked_at:checkedAt,
    ...(snapshot.complete?{last_success_at:checkedAt}:{}),status:snapshot.complete?'ok':'partial',
    unavailable_repositories:snapshot.missingRepositories||[],
    entry_count:imported.length,lease_id:null,lease_until:null}).eq('id',source).eq('lease_id',begun.lease).select('id'));
   if(!stateUpdated?.length)throw Error('Channel source sync lease lost; saved data kept');
   return {ok:true,...result,...merged,probed:snapshot.probed,repaired:snapshot.repaired,
    complete:snapshot.complete,unavailable_repositories:snapshot.missingRepositories};
  }
  const channels:any[]=source==='livetv'?await readAllPages(()=>client.from('channels')
   .select('id,name,epg_id,epg_source,is_active').eq('is_active',true).order('id'),
   {maxRows:5000,label:'LiveTV channels'}):[];
  stage='saved-catalog';
  const githubSettings=['darkbyte','repository'].includes(source)
   ?await check(client.from('github_source_settings').select('repository,format,enabled,mapping,priority').order('repository')):null;
  const configuredRepositories=githubSettings?.map((row:any)=>row.repository);
  const activeRepositories=githubSettings?.filter((row:any)=>row.enabled).map((row:any)=>row.repository);
  const priorities=Object.fromEntries((githubSettings||[]).map((row:any)=>[row.repository,row.priority||0]));
  const previousCatalog:any[]=source==='darkbyte'
   ?await readAllPages(()=>client.from('channel_source_catalog')
     .select('id,provider,kind,name,category,image_url,source_file,playlist_url,streams,unsupported_count,event_meta')
     .eq('source_id','darkbyte').eq('is_present',true).order('id'),
     {pageSize:1000,maxRows:20000,label:'Previous catalogue'})
   :[];
  stage='published-snapshot';
  let snapshot:any;
  const previousRepository:any[]=[];
  if(source==='repository'){
   const hub=await readStreamHub(client);
   if(!hub.state.revision)throw Error('Stream Hub snapshot unavailable; retry after refresh');
   // A failed refresh changes the health status but leaves the committed
   // revision and its source coverage untouched.
   const committedState={...hub.state,status:hub.state.unavailable_repositories.length?'partial':'ok'};
   previousRepository.push(...await readAllPages(()=>client.from('channel_source_catalog')
     .select('id,streams,event_meta,repository_match_imports(entry_id),channel_source_match_links(entry_id),channel_source_links(entry_id)')
     .eq('source_id','repository').eq('is_present',true).order('id'),
     {label:'Previous repository catalogue'}));
   snapshot=await repositoryMatchesFromHub(hub.entries,{revision:activeRepositories?hub.state.revision+':'+JSON.stringify(activeRepositories.map((repo:string)=>[repo,priorities[repo]])):hub.state.revision,
    ...repositoryFixtureScope(committedState),previous:previousRepository,repositories:activeRepositories,useSavedHub:Boolean(githubSettings),priorities});
  }else if(source==='livetv')snapshot=await fetchLiveTvSports({revision:force?null:begun.revision,channels});
  else snapshot=await fetchConnectedGithubCatalog({revision:force?null:begun.revision,previous:previousCatalog,settings:githubSettings,githubToken:githubToken()});
  let removedRepositoryIds:string[]=[];
  if(source==='repository'){
   const reconciled=reconcilePriorRepositoryFixtures(snapshot.entries,previousRepository,{partial:!snapshot.complete});
   snapshot.entries=collectLive2Mpds(reconciled.entries);
   snapshot.revision=await sourceHash('live2-mpd-v3:'+snapshot.revision);
   if(!snapshot.complete){
    // Unobserved origins retain their saved lines. The only exceptions are
    // duplicate catalog rows corroborated by exact fixture evidence.
    snapshot.entries=preserveRepositoryMatchLines(snapshot.entries,unobservedRepositoryEntries(snapshot,previousRepository,configuredRepositories));
    removedRepositoryIds=[...new Set([...reconciled.superseded,...confirmedRepositoryRemovals(snapshot,previousRepository,configuredRepositories)])];
   }
  }

  // B2-10: lease must still be ours before commit side effects.
  const leaseRow=await check(client.from('channel_source_state')
   .select('lease_id,lease_until').eq('id',source).single());
  if(leaseRow.lease_id!==begun.lease||
     !(Date.parse(leaseRow.lease_until||'')>Date.now()))
   throw Error('Channel source sync lease lost; saved data kept');
  stage='commit';
  if(source==='darkbyte')return await check(client.rpc('commit_stream_hub_source_health',{
   p_lease:begun.lease,p_revision:snapshot.revision,p_entries:snapshot.entries,
   p_unavailable_repositories:snapshot.missingRepositories||[],
   p_unavailable_source_files:snapshot.darkbyteFailedPaths||[],
   p_source_results:snapshot.sourceResults||[],
  }));
  const result=source==='repository'&&!snapshot.complete
   ?await check(client.rpc('commit_repository_partial_snapshot',{
     p_lease:begun.lease,p_revision:snapshot.revision,p_entries:snapshot.entries,p_removed_ids:removedRepositoryIds,
    }))
   :await check(client.rpc("commit_connected_channel_source_sync",{
   p_source:source,p_lease:begun.lease,p_revision:snapshot.revision,p_entries:snapshot.entries,
   p_complete:snapshot.complete,p_unchanged:snapshot.unchanged||source==='repository'&&snapshot.revision===begun.revision,
    }));
  if(source!=='repository')return result;
  const expiry=await check(client.rpc('prune_finished_repository_fixtures',{p_preview:false})).catch(error=>{
   console.warn('Repository retention failed',{code:error.code||'unknown'});
   return null;
  });
  if(expiry===null)return {...result,retention_status:'unavailable'};
  if(!expiry.count)return {...result,expired_count:0};
  const state=await check(client.from('channel_source_state').select('entry_count').eq('id','repository').single());
  return {...result,entry_count:state.entry_count,expired_count:expiry.count};
 }catch(error){
  console.error('Channel source sync failed',{source,stage,code:(error as any)?.code||'source_fetch',reason:(error as Error)?.name});
  // B3-31: only mark unavailable pre-commit; a committed snapshot stays ok.
  if(stage!=='commit')await client.from("channel_source_state").update({status:"unavailable",last_checked_at:new Date().toISOString(),unavailable_source_files:[],
   lease_id:null,lease_until:null}).eq("id",source).eq("lease_id",begun.lease);
  else await client.from("channel_source_state").update({lease_id:null,lease_until:null})
   .eq("id",source).eq("lease_id",begun.lease);
  throw new Error("The published channel source is unavailable. Saved channels were kept.");
 }
}
let githubRefreshPending:Promise<any>|null=null;
let githubRefreshHubPending=false;
function queueGithubRefresh(client:any,refreshHub:boolean){
 // B-24: hub refresh while non-hub pending is queued, not dropped.
 if(githubRefreshPending&&refreshHub&&!githubRefreshHubPending){
  githubRefreshHubPending=true;
  const chained=githubRefreshPending.then(()=>refreshGithubCatalogues(client,true))
   .finally(()=>{if(githubRefreshPending===chained){githubRefreshPending=null;githubRefreshHubPending=false;}});
  githubRefreshPending=chained;
  EdgeRuntime.waitUntil(chained);
  return json({ok:true,sync_pending:true,hub_queued:true});
 }
 if(!githubRefreshPending){
  githubRefreshHubPending=refreshHub;
  githubRefreshPending=refreshGithubCatalogues(client,refreshHub)
   .finally(()=>{githubRefreshPending=null;githubRefreshHubPending=false;});
 }
 EdgeRuntime.waitUntil(githubRefreshPending);
 return json({ok:true,sync_pending:true});
}
async function refreshGithubCatalogues(client:any,refreshHub:boolean){
 try{
  if(refreshHub){
   const hub=await synchronize(client,true,'darkbyte');
   if(hub.busy||hub.skipped)return false;
  }
  const fixtures=await synchronize(client,true,'repository');
  return !fixtures.busy&&!fixtures.skipped;
 }catch{return false;}
}
export async function channelSourceRequest(req:Request,client:any){
 if(req.method==="OPTIONS")return new Response("ok",{headers:cors});
 if(req.method!=="POST")return json({error:"POST only"},405);
 if(req.headers.has("x-nca-channel-source-key")&&!secretAttemptAllowed("channel-source-pulse",req))
  return json({error:"Too many attempts"},429);
 let role;
 try{role=await access(req,client);}catch{return json({error:"Could not verify Admin access"},503);}
 if(!role&&req.headers.has("x-nca-channel-source-key"))noteSecretFailure("channel-source-pulse",req);
 // B3-16 per-admin limit on expensive actions (direct calls included).
 if(role&&role!=="scheduler"&&!allowRate("channel-source-sync-admin",role,30)) // B-2
  return json({error:"Too many admin requests"},429);
 if(!role)return json({error:"Admin authorization required"},403);
 let body;
 try {
  body=JSON.parse(await readLimitedText(req,{limit:512*1024})||'{}');
  if(!body||typeof body!=='object'||Array.isArray(body))throw new SyntaxError();
 } catch (error) {
  return json({error:"Invalid channel-source request"},(error as any)?.status || (error instanceof RangeError ? 413 : 400));
 }
 const action=String(body.action||"catalog");
 const source=['livetv','repository','repository-imports'].includes(body.source)?body.source:'darkbyte';
 if(role==="scheduler"&&action!=="sync")return json({error:"Scheduler can only sync"},403);
 const isAdmin=role!=="scheduler";
 try{
  if(action==='github_sources'){
   const [entries,state,health]=await Promise.all([
    check(client.rpc('get_github_source_settings_v2')),
    check(client.from('channel_source_state').select(stateColumns).eq('id','darkbyte').single()),
    check(client.from('github_source_settings').select('repository,priority,sync_checked_at,sync_status,sync_files')),
   ]);
   const metadata=new Map<string,Record<string,unknown>>((health||[]).map((row:any)=>[row.repository,row]));
   return json({ok:true,entries:(entries||[]).map((row:any)=>({...row,...(metadata.get(row.repository)||{})})),state});
  }
  if(action==='github_backup'){
   const entries=await check(client.from('github_source_settings')
    .select('repository,format,mapping,display_name,enabled,priority').order('repository'));
   return json({ok:true,backup:{version:1,sources:entries}});
  }
  if(action==='github_restore'){
   const raw=body.backup;
   if(raw?.version!==1||!Array.isArray(raw.sources)||raw.sources.length<1||raw.sources.length>20)
    return json({ok:false,code:'invalid_source_backup'});
   let entries;
   try{
    entries=raw.sources.map((row:any)=>{
     const repository=githubRepository('https://github.com/'+row.repository).toLowerCase();
     const format=row.format;
     const priority=row.priority??0;
     const name=row.display_name??null;
     if(!['darkbyte','cfy','smiptv','allrounder','smsports','dudetv','nnn','json'].includes(format)
       ||typeof row.enabled!=='boolean'||!Number.isInteger(priority)||priority<0||priority>100
       ||name!==null&&(typeof name!=='string'||!name.trim()||[...name].length>60||/[\u0000-\u001f\u007f]/.test(name)))throw Error('Invalid source config');
     if(format==='darkbyte'&&repository!=='darkbyteprojects/iptv_png')throw Error('Invalid source config');
     return {repository,format,priority,display_name:name,enabled:row.enabled,mapping:format==='json'?githubMapping(row.mapping):null};
    });
    if(new Set(entries.map((row:any)=>row.repository)).size!==entries.length)throw Error('Duplicate repo');
   }catch{return json({ok:false,code:'invalid_source_backup'});}
   try{
    const restored=await check(client.rpc('restore_github_sources',{p_entries:entries}));
    EdgeRuntime.waitUntil(refreshGithubCatalogues(client,true));
    return json({ok:true,sync_pending:true,restored});
   }catch{return json({ok:false,code:'invalid_source_backup'});}
  }
  if(action==='github_priority'){
   let repository;
   try{repository=githubRepository(body.url).toLowerCase();}catch{return json({ok:false,code:'invalid_source'});}
   if(!Number.isInteger(body.priority)||body.priority<0||body.priority>100)return json({ok:false,code:'invalid_source'});
   const saved=await check(client.rpc('set_github_source_priority',{p_repository:repository,p_priority:body.priority}));
   return saved===true?queueGithubRefresh(client,false):json({ok:false,code:'invalid_source'});
  }
  if(action==='github_mapping'||action==='github_update_mapping'){
   let repository;
   try{repository=githubRepository(body.url).toLowerCase();}catch{return json({ok:false,code:'invalid_source'});}
   const saved=await check(client.from('github_source_settings').select('format,mapping,built_in')
    .eq('repository',repository).maybeSingle());
   if(!saved)return json({ok:false,code:'invalid_source'});
   if(saved.built_in)return json({ok:false,code:'built_in_source'});
   if(action==='github_mapping')return json({ok:true,format:saved.format,mapping:saved.mapping});
   if(!body.mapping)return json({ok:false,code:'github_mapping_required'});
   let found;
   try{
    found=await inspectGithubSource({url:body.url,mapping:body.mapping},{githubToken:githubToken()});
    const entries=await githubCatalogEntries(found.source,found.docs,found.revision);
    if(!entries.length)return json({ok:false,code:'empty_source'});
   }catch{return json({ok:false,code:'github_preview_failed'});}
   const updated=await check(client.rpc('update_github_source_mapping',{p_repository:repository,p_mapping:found.mapping}));
   return updated===true?queueGithubRefresh(client,true):json({ok:false,code:'invalid_source'});
  }
  if(action==='github_preview'||action==='github_add'){
   try{
    const found=await inspectGithubSource(body,{githubToken:githubToken()});
    const entries=await githubCatalogEntries(found.source,found.docs,found.revision);
    if(action==='github_preview'){
     const [football,combat]=await Promise.all([
      repositoryMatchesFromHub(entries,{repositories:[found.repository]}),combatEventsFromHub(entries),
     ]);
     return json({ok:true,repository:found.repository,format:found.format,mapping:found.mapping,files:found.docs.map((doc:any)=>doc.path),
      count:entries.length,football:football.entries.length,combat:combat.length,
      sample:entries.slice(0,5).map(row=>({
       name:row.name,category:row.category,
       home:row.event_meta.home_team,away:row.event_meta.away_team,
       home_logo:row.event_meta.home_logo_url,away_logo:row.event_meta.away_logo_url,
       kickoff_at:row.event_meta.kickoff_at,source_date:row.event_meta.source_civil_date,source_time:row.event_meta.source_time,
       lines:row.streams.filter((line:any)=>line.configuration_status!=='requires_drm').length,
       unavailable_lines:row.streams.filter((line:any)=>line.configuration_status==='requires_drm').length+(row.unsupported_count??0),
       source_file:row.source_file,
      }))});
    }
    if(!entries.length)return json({ok:false,code:'empty_source'});
    const added=await check(client.rpc('add_github_source',{
     p_repository:found.repository,p_format:found.format,p_mapping:found.mapping,
    }));
    if(!added)return json({ok:false,code:'source_exists_or_full'});
   }catch(error){
    const failure=error as {code?:string,suggestedPath?:string};
    if(failure.code==='github_mapping_required'){
     return json({ok:false,code:failure.code,suggested_path:failure.suggestedPath});
    }
    return json({ok:false,code:'github_preview_failed'});
   }
   return queueGithubRefresh(client,true);
  }
  if(action==='github_toggle'){
   if(typeof body.enabled!=='boolean')return json({ok:false,code:'invalid_source'});
   let requested;
   try{requested=githubRepository(body.url);}catch{return json({ok:false,code:'invalid_source'});}
   try{
    const settings=await check(client.from('github_source_settings').select('repository'));
    const repository=settings.find((row:any)=>row.repository.toLowerCase()===requested.toLowerCase())?.repository;
    if(!repository)return json({ok:false,code:'invalid_source'});
    const saved=await check(client.rpc('set_github_source_enabled',{p_repository:repository,p_enabled:body.enabled}));
    if(saved!==true)return json({ok:false,code:'invalid_source'});
    EdgeRuntime.waitUntil(refreshGithubCatalogues(client,body.enabled));
    return json({ok:true,enabled:body.enabled,sync_pending:true});
   }catch(error){
    console.warn('GitHub source toggle failed',{code:(error as any)?.code||'toggle_failed'});
    return json({ok:false,error:'Could not change the GitHub source. Refresh before retrying.'},503);
   }
  }
  if(action==='github_rename'||action==='github_remove'){
   let repository;
   try{repository=githubRepository(body.url).toLowerCase();}catch{return json({ok:false,code:'invalid_source'});}
   if(action==='github_rename'){
    const label=typeof body.display_name==='string'?body.display_name.trim():null;
    if(label===null||[...label].length>60||/[\u0000-\u001f\u007f]/.test(label)){
     return json({ok:false,code:'invalid_source_name'});
    }
    const saved=await check(client.rpc('rename_github_source',{p_repository:repository,p_display_name:label||null}));
    return saved===true?json({ok:true}):json({ok:false,code:'invalid_source'});
   }
   const removed=await check(client.rpc('remove_github_source',{p_repository:repository}));
   if(removed==='built_in')return json({ok:false,code:'built_in_source'});
   if(removed==='removed')return queueGithubRefresh(client,true);
   // An already removed source makes a retried Remove request idempotent.
   return json({ok:true});
  }
  if(action==='github_sync')return queueGithubRefresh(client,true);
  if(action==="sync")return json(await synchronize(client,isAdmin,source));
  if(action==='state')return json({ok:true,state:await check(client.from('channel_source_state').select(stateColumns).eq('id',source).single())});
  if(action==='combat_catalog'||action==='combat_details'){
   const hub=await readCombatGroups(client);
   const groups=hub.groups;
   if(action==='combat_details'){
    const entry=groups.find(row=>row.id===body.entry_id);if(!entry)return json({error:'Combat event unavailable'},404);
    return json({ok:true,entry,state:hub.state});
   }
   const query=String(body.query||'').trim().toLowerCase().slice(0,120),page=Math.max(0,Math.min(1000,Number(body.page)||0));
   const rows=groups.filter(row=>(!body.category||body.category==='all'||row.category===body.category)&&
    (!body.status||body.status==='all'||row.status===body.status)&&
    combatMatchesQuery(row,query));
   return json({ok:true,state:hub.state,total:rows.length,page,entries:rows.slice(page*50,page*50+50).map(({lines,...entry})=>entry)});
  }
  if(action==='updates'&&source==='repository-imports'){
   const page=Math.max(0,Math.min(100,Number(body.page)||0));
   const {data,error,count}=await client.from('channel_repository_imports')
    .select('repository,metadata,channel_lines(id,label,configuration_status,channels(id,name,category))',{count:'estimated'})
    .order('fingerprint').range(page*100,page*100+99);
   if(error)throw new Error('Import update history unavailable');
   return json({ok:true,entries:(data||[]).map(publicRepositoryUpdate),total:count||0});
  }
  if(action==="catalog"){
   const page=Math.max(0,Math.min(1000,Number(body.page)||0));
   // Pick Big Matches sends kind=event. Tools requests the review catalogue.
   const catalogTable = source !== "repository" ? "channel_source_catalog"
    : body.kind === "event" ? "repository_confirmed_catalog" : "repository_current_catalog";
   let query=client.from(catalogTable)
    .select("id,provider,kind,name,category,image_url,stream_count,unsupported_count,playlist_url,updated_at,epg_id,epg_source,region,event_meta",{count:"estimated"})
    .eq("source_id",source)
    .eq("is_present",true);
   if([1,2,3,4,5,6,9,10,11,12,13,14,15].includes(Number(body.provider)))query=query.eq("provider",Number(body.provider));
   if(source==='darkbyte'&&typeof body.github_repository==='string'){
    let repository;
    try{repository=githubRepository('https://github.com/'+body.github_repository);}
    catch{return json({ok:false,code:'invalid_source'});}
    query=query.eq('event_meta->>source_repository',repository);
   }
   if(["channel","event","video","playlist"].includes(body.kind))query=query.eq("kind",body.kind);
   const search=String(body.query||"").trim().slice(0,120).replace(/[\\%_]/g,"\\$&");
   if(search){
    if(source==='repository'||source==='darkbyte'){
     const pattern=JSON.stringify('%'+search+'%');
     query=query.or(['name','event_meta->>league','event_meta->>home_team','event_meta->>away_team'].map(field=>field+'.ilike.'+pattern).join(','));
    }else query=query.ilike("name","%"+search+"%");
   }
   if(source==='repository'&&typeof body.kickoff_day==='string'&&/^\d{4}-\d{2}-\d{2}$/.test(body.kickoff_day)){
    const start=Date.parse(body.kickoff_day+'T00:00:00+06:30');
    if(!Number.isFinite(start))return json({ok:false,error:'Invalid kickoff date'},400);
    query=query.gte('event_meta->>kickoff_at',new Date(start).toISOString())
     .lt('event_meta->>kickoff_at',new Date(start+86400000).toISOString());
   }
   if(source==='repository')query=query.order('event_meta->>kickoff_at',{ascending:true,nullsFirst:false});
   const {data,error,count}=await query.order("name").order("id").range(page*100,page*100+99);
   if(error)throw new Error("Catalog unavailable");
   const ids=(data||[]).map((row:any)=>row.id);
   const linked=ids.length?await check(client.from("channel_source_links")
    .select("entry_id,channel_id,follow_updates,source_missing,last_synced_at").in("entry_id",ids)):[];
   const byId=new Map(linked.map((row:any)=>[row.entry_id,row]));
   const state=await check(client.from("channel_source_state").select(stateColumns).eq("id",source).single());
   let repositoryEmptyReason:string|undefined;
   if(source==='repository'&&body.kind==='event'&&!count&&page===0){
    if(state.status==='unavailable'||state.status==='partial'){
     repositoryEmptyReason='source_sync_incomplete';
    }else if(typeof body.kickoff_day==='string'&&/^\d{4}-\d{2}-\d{2}$/.test(body.kickoff_day)){
     let pending=client.from('repository_current_catalog').select('id',{count:'estimated',head:true})
      .is('event_meta->>kickoff_at',null).eq('event_meta->>source_civil_date',body.kickoff_day);
     if(search){
      const pattern=JSON.stringify('%'+search+'%');
      pending=pending.or(['name','event_meta->>league','event_meta->>home_team','event_meta->>away_team'].map(field=>field+'.ilike.'+pattern).join(','));
     }
     const status=await pending;
     if(!status.error&&status.count>0)repositoryEmptyReason='kickoff_unconfirmed';
    }
    repositoryEmptyReason??='no_matches';
   }
   return json({ok:true,state,total:count||0,page,...(repositoryEmptyReason?{repository_empty_reason:repositoryEmptyReason}:{}),
    entries:(data||[]).map((row:any)=>({...row,connection:byId.get(row.id)||null}))});
  }
  if(action==="settings"){
   if(typeof body.enabled!=="boolean")return json({error:"Invalid sync setting"},400);
   const updated=await check(client.from("channel_source_state").update({enabled:body.enabled}).eq("id",source).select("id"));
   if(!updated?.length)return json({error:"Sync setting target not found"},404);
   return json({ok:true});
  }
  const id=String(body.entry_id||"");
  if(!(source==='repository'?/^repo:match:[a-f\d]{28}$/:source==='livetv'?/^ltv:channel:[a-f\d]{28}$/:/^(?:db:p[1-6]:(?:channel|event|video|playlist)|gh:(?:smiptv|allrounder|smsports|dudetv|cfy|nnn|custom-[a-f0-9]{16})):[a-f\d]{28}$/).test(id))return json({error:"Invalid source entry"},400);
  if(action==="details"){
   const entry=await check(client.from("channel_source_catalog").select("id,name,kind,streams,playlist_url,is_present,event_meta").eq("id",id).eq('source_id',source).single());
   return json({ok:true,entry});
  }
  if(action==='add_match'){
   const match=String(body.match_id||''),lineId=String(body.source_line_id||'');
   if(!/^[a-f\d]{8}-[a-f\d]{4}-[a-f\d]{4}-[a-f\d]{4}-[a-f\d]{12}$/i.test(match)||!lineId||lineId.length>100)
    return json({error:'Invalid match or source line'},400);
   const entry=await check(client.from('channel_source_catalog').select('streams').eq('id',id).eq('source_id',source).eq('is_present',true).single());
   const line=(entry.streams||[]).find((item:any)=>item.id===lineId);
   if(!line)return json({error:'Source line unavailable'},404);
   if(line.configuration_status==='requires_drm'||await sportsNeedsDrm([line]))return json({ok:false,code:'drm_required',error:'This line needs a DRM configuration.'});
   return json({ok:true,...await check(client.rpc('add_connected_source_line_to_match',{
    p_entry_id:id,p_source_line_id:lineId,p_match_id:match,
   }))});
  }
  if(action==="import"){
   if(source==='repository')return json({error:'Repository fixtures are added to a match, not published as TV channels'},400);
   if(source==='livetv'){
    const entry=await check(client.from('channel_source_catalog').select('streams').eq('id',id).eq('source_id',source).single());
    if(await sportsNeedsDrm(entry.streams||[]))return json({ok:false,error:'This source needs a DRM configuration that is not provided. The saved channel was kept.',code:'drm_required'});
   }
   const target=body.channel_id==null?null:String(body.channel_id);
   if(target&&!/^[a-f\d]{8}-[a-f\d-]{27}$/i.test(target))return json({error:"Invalid channel"},400);
   return json({ok:true,...await check(client.rpc(source==='livetv'?"import_connected_channel_source_entry":"link_channel_source_entry",{
    p_entry_id:id,p_target_channel_id:target,p_refresh_only:false,
   }))});
  }
  if(action==="follow"){
   if(typeof body.enabled!=="boolean")return json({error:"Invalid follow setting"},400);
   const followed=await check(client.from("channel_source_links").update({follow_updates:body.enabled}).eq("entry_id",id).select("entry_id"));
   if(!followed?.length&&!body.enabled)return json({error:"Source link not found"},404);
   if(body.enabled)await check(client.rpc(source==='livetv'?"import_connected_channel_source_entry":"link_channel_source_entry",{p_entry_id:id,p_refresh_only:true}));
   return json({ok:true});
  }
  if(action==="unlink"){
   await check(client.from("channel_source_links").delete().eq("entry_id",id));
   return json({ok:true});
  }
  return json({error:"Unsupported channel source action"},400);
 }catch{return json({error:"Could not complete the channel source request. Saved channels were kept."},503);}
}
Deno.serve(async(req:Request)=>{
 const url=Deno.env.get("SUPABASE_URL"),key=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
 if(!url||!key)return json({error:"Server not configured"},503);
 const client=createClient(url,key,{auth:{persistSession:false,autoRefreshToken:false}});
 return channelSourceRequest(req,client);
});
