import {test} from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {stripTypeScriptTypes} from 'node:module';
import {REPOSITORY_TREE_SOURCES,_resetRepositoryTreesCache} from '../supabase/functions/_shared/repository_trees.mjs';
test.beforeEach(()=>_resetRepositoryTreesCache());
const path=new URL('../supabase/functions/channel-source-sync/index.ts',import.meta.url);
let code=readFileSync(path,'utf8').replace(/^import .*jsr:.*;\n/gm,'')
 .replace(/(['"])(\.\.\/_shared\/[^'"]+\.mjs)\1/g,(_,q,p)=>JSON.stringify(new URL(p,path).href));
code='const createClient=()=>{throw Error("No external database");};\n'+code;
const before=globalThis.Deno;globalThis.Deno={serve:()=>{},env:{get:name=>({SUPABASE_URL:'https://backend.example.org',SUPABASE_ANON_KEY:'fixture-public'})[name]}};
// B2-05: admin check is the live-session RPC (fetch), not a profiles lookup.
let sessionRole='admin';
const previousFetch=globalThis.fetch;
const authFetch=async url=>{
 assert(String(url).endsWith('/rest/v1/rpc/check_source_match_admin_session'));
 return Response.json(sessionRole==='admin'?'admin':'forbidden');
};
globalThis.fetch=authFetch;
const {channelSourceRequest}=await import('data:text/javascript;base64,'+Buffer.from(stripTypeScriptTypes(code)).toString('base64'));
let fixtureSeq=0;
function fixture(role='admin',{moveSnapshot=false}={}){
 const fixtureId=++fixtureSeq;
 sessionRole=role;
 const sha='a'.repeat(40),rows=REPOSITORY_TREE_SOURCES.map((repository,i)=>({id:i===2?'gh:smsports:'+('c'.repeat(28)):'cached-'+i,kind:i===2?'event':'channel',source_id:'darkbyte',is_present:true,provider:1,name:'Catalog '+i,category:'Sports',source_file:'fixture.json',unsupported_count:0,streams:[],event_meta:{source_repository:repository,source_revision:sha,catalog_schema_version:3,source_parser_version:repository==='sportlive18/NNN'?6:1,
  ...(i===2?{source_category:'UFC',league:'UFC 323',home_team:'Fighter A',away_team:'Fighter B',kickoff_at:'2026-11-22T17:00:00Z',end_at:'2026-11-22T19:00:00Z'}:{})}}));
 const state={id:'darkbyte',status:'ok',enabled:true,revision:'fixture-'+fixtureId,entry_count:rows.length,lease_id:'fixture-lease',lease_until:new Date(Date.now()+3600000).toISOString(),last_checked_at:'2026-11-22T00:00:00Z',catalog_schema_version:3,unavailable_repositories:[]};
 let stateReads=0;
 const rpcs=[];
 const client={auth:{getUser:async()=>({data:{user:{id:'owner'}}})},from(table){
  const conditions=[];let start=0,end=9999,one=false;
  const query={select(){return query;},eq(k,v){conditions.push(row=>row[k]===v);return query;},in(k,vs){conditions.push(row=>vs.includes(row[k]));return query;},gt(k,v){conditions.push(row=>row[k]>v);return query;},limit(n){end=start+n-1;return query;},order(){return query;},range(a,b){start=a;end=b;return query;},single(){one=true;return query;},maybeSingle(){return query;},
   then(resolve,reject){const data=table==='profiles'?{role}:table==='github_source_settings'?null:table==='channel_source_state'?
    {...state,last_checked_at:moveSnapshot&&stateReads++>0?'2026-11-22T00:01:00Z':state.last_checked_at}:rows.filter(row=>conditions.every(match=>match(row))).slice(start,end+1);return Promise.resolve({data:one&&Array.isArray(data)?data[0]:data,error:null}).then(resolve,reject);}};
  return query;
 },async rpc(name,args){rpcs.push({name,args});return {data:name==='begin_connected_channel_source_sync'?{lease:'fixture-lease'}:{ok:true,entry_count:args.p_entries.length},error:null};}};
 return {client,rows,rpcs,sha};
}
let reqSeq=0;
const req=body=>new Request('https://api.example.org/source-sync',{method:'POST',headers:{authorization:'Bearer session-fixture-'+(++reqSeq),'Content-Type':'application/json'},body:JSON.stringify(body)});
test('Hub refresh retains channel rows while combat reads only committed events without running sync',async()=>{
 const f=fixture();
 globalThis.fetch=async address=>String(address).includes('/rest/v1/rpc/')?authFetch(address)
  :(assert(String(address).endsWith('repository-trees.json')),Response.json({fetched_at:new Date().toISOString(),repositories:Object.fromEntries(REPOSITORY_TREE_SOURCES.map(repo=>[repo,{sha:f.sha,truncated:false,tree:[]}]))}));
 try{
  const response=await channelSourceRequest(req({action:'sync'}),f.client);assert.equal(response.status,200);
  const committed=f.rpcs.find(r=>r.name==='commit_stream_hub_source_health').args.p_entries;
  assert.equal(committed.length,f.rows.length);assert(committed.some(row=>row.kind==='channel'));
  f.rpcs.length=0;globalThis.fetch=async address=>String(address).includes('/rest/v1/rpc/')
   ?authFetch(address):(()=>{throw Error('Combat browsing must not fetch GitHub');})();
  const combat=await channelSourceRequest(req({action:'combat_catalog'}),f.client);const data=await combat.json();
  assert.equal(combat.status,200);assert.equal(data.total,1);assert.equal(data.entries[0].category,'ufc');assert.equal(data.entries[0].lines,undefined);
  assert.equal(f.rpcs.length,0);
  const details=await channelSourceRequest(req({action:'details',entry_id:f.rows[2].id}),f.client);assert.equal(details.status,200);assert.equal((await details.json()).entry.id,f.rows[2].id);
  assert.equal((await channelSourceRequest(req({action:'details',entry_id:'gh:foreign:'+('c'.repeat(28))}),f.client)).status,400);
  assert.equal((await channelSourceRequest(req({action:'combat_catalog'}),fixture('viewer').client)).status,403);
 }finally{globalThis.fetch=authFetch;}
});

test('Combat retries when a sync commits during the snapshot read',async()=>{
 const f=fixture('admin',{moveSnapshot:true});
 const response=await channelSourceRequest(req({action:'combat_catalog'}),f.client);
 assert.equal(response.status,200);
 const data=await response.json();
 assert.equal(data.total,1);
 assert.equal(data.state.last_checked_at,'2026-11-22T00:01:00Z');
 assert.equal(f.rpcs.length,0);
});

test('GitHub toggle confirms an explicit Off state after Admin authorization',async()=>{
 const oldRuntime=globalThis.EdgeRuntime;
 const pending=[];
 globalThis.EdgeRuntime={waitUntil:task=>pending.push(task)};
 const call={action:'github_toggle',url:'https://github.com/sportlive18/NNN',enabled:false};
 let changes=0;
 function client(role){
  sessionRole=role;
  return {auth:{getUser:async()=>({data:{user:{id:'owner'}}})},from:table=>({
   select(){return this;},eq(){return this;},
   maybeSingle:async()=>({data:{role},error:null}),
   then(resolve){assert.equal(table,'github_source_settings');resolve({data:[{repository:'sportlive18/NNN'}],error:null});},
  }),rpc:async(name,args)=>{
   if(name==='begin_connected_channel_source_sync')return {data:{busy:true},error:null};
   assert.equal(name,'set_github_source_enabled');
   assert.deepEqual(args,{p_repository:'sportlive18/NNN',p_enabled:false});
   changes++;
   return {data:true,error:null};
  }};
 }
 try{
  assert.equal((await channelSourceRequest(req(call),client('viewer'))).status,403);
  const response=await channelSourceRequest(req(call),client('admin'));
  assert.equal(response.status,200);
  assert.deepEqual(await response.json(),{ok:true,enabled:false,sync_pending:true});
  assert.equal(changes,1);
  await Promise.all(pending);
 }finally{globalThis.EdgeRuntime=oldRuntime;}
});

test('Admin rename and remove use the saved repository identity',async()=>{
 const runtime=globalThis.EdgeRuntime;
 const pending=[];
 globalThis.EdgeRuntime={waitUntil:task=>pending.push(task)};
 const calls=[];
 const client=(role,removal='removed')=>{sessionRole=role;return {
  auth:{getUser:async()=>({data:{user:{id:'owner'}}})},
  from:()=>({select(){return this;},eq(){return this;},maybeSingle:async()=>({data:{role}})}),
  rpc:async(name,args)=>{
   calls.push({name,args});
   return {data:name==='rename_github_source'?true:name==='remove_github_source'?removal:{busy:true}};
  },
 };};
 const url='https://github.com/Example-owner/fixtures';
 try{
  const denied=await channelSourceRequest(req({action:'github_remove',url}),client('viewer'));
  assert.equal(denied.status,403);
  const rename=await channelSourceRequest(req({action:'github_rename',url,display_name:' Source 1 '}),client('admin'));
  assert.deepEqual(await rename.json(),{ok:true});
  assert.deepEqual(calls.shift(),{name:'rename_github_source',args:{p_repository:'example-owner/fixtures',p_display_name:'Source 1'}});
  const restricted=await channelSourceRequest(req({action:'github_remove',url}),client('admin','built_in'));
  assert.equal((await restricted.json()).code,'built_in_source');
  assert.equal(pending.length,0);
  const removed=await channelSourceRequest(req({action:'github_remove',url}),client('admin'));
  assert.deepEqual(await removed.json(),{ok:true,sync_pending:true});
  await Promise.all(pending);
  assert.deepEqual(calls.map(call=>call.name),['remove_github_source','remove_github_source','begin_connected_channel_source_sync']);
 }finally{globalThis.EdgeRuntime=runtime;}
});

test.after(()=>{globalThis.Deno=before;globalThis.fetch=previousFetch;});
