import { verifyAdminSession } from "../_shared/admin_session.mjs";
import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import {createClient} from "jsr:@supabase/supabase-js@2.49.1";
import {findVerifiedGuideMatches,isAuthorizedKeylessLine} from "../_shared/nca_epg_auto_match.mjs";
import {readLimitedJson} from "../_shared/limited_body.mjs";
import {secretAttemptAllowed,noteSecretFailure} from "../_shared/secret_compare.mjs";
import {allowRate} from "../_shared/rate_limit.mjs";

// Server-side guide reconciliation. Cron and verified NCA administrators only.
// Never return playback credentials, DRM keys or channel stream URLs.
// B2-25: never spend Vercel free-plan invocations on guide enrichment;
// Cloudflare routes only.
const SOURCES=["https://football-api.nyeinchanaung.us.ci"]; // B3-28 dead workers.dev fallback removed
const json=(data:any,status=200)=>Response.json(data,{status,headers:{"Cache-Control":"no-store"}});
const hex=(bytes:any)=>Array.from(bytes,(x:any)=>x.toString(16).padStart(2,"0")).join("");
async function hash(value:any){return hex(new Uint8Array(await crypto.subtle.digest("SHA-256",new TextEncoder().encode(value))));}
function equal(a:any,b:any){
 if(typeof a!=="string"||typeof b!=="string"||a.length!==b.length)return false;
 let d=0;for(let i=0;i<a.length;i++)d|=a.charCodeAt(i)^b.charCodeAt(i);return d===0;
}
async function authorize(req:any,admin:any){
 const auth=req.headers.get("authorization")||"";
 const pulse=req.headers.get("x-nca-auto-map-key");
 if(pulse){
  if(!/^[0-9a-f]{64}$/i.test(pulse)||!secretAttemptAllowed("auto-match-pulse",req))return false;
  const {data,error}=await admin.from("nca_epg_auto_sync_auth").select("secret_sha256").eq("id",1).maybeSingle();
  const ok=!error && !!data?.secret_sha256 && equal(await hash(pulse),data.secret_sha256);
  if(!ok)noteSecretFailure("auto-match-pulse",req);
  return ok ? "cron" : null;
 }
 const verified=await verifyAdminSession({authorization:auth,
  base:Deno.env.get("SUPABASE_URL"),
  key:Deno.env.get("SUPABASE_ANON_KEY")||Deno.env.get("SUPABASE_PUBLISHABLE_KEY")});
 return verified.ok ? (verified.actorId || "admin") : null;
}
const checked=async(query:any,label:any)=>{
 const {data,error}=await query;
 if(error)throw new Error(label+" failed");
 return data||[];
};
async function checkedPages(build:any,label:any,maxRows=10000){
 const rows=[];
 for(let offset=0;;offset+=500){
  if(offset>=maxRows){
   const extra=await checked(build().order('id').range(offset,offset),label);
   if(extra.length)throw new Error(label+" exceeds sync budget");
   return rows;
  }
  const page=await checked(build().order('id').range(offset,Math.min(offset+500,maxRows)-1),label);
  rows.push(...page);if(page.length<500)return rows;
 }
}
let guideCache:{until:number,guide:any}|null=null;
async function guideFromNCA(now:any){
 if(guideCache&&guideCache.until>Date.now())return guideCache.guide;
 const date=new Date(now.getTime()+390*60000).toISOString().slice(0,10);
 for(const base of SOURCES){
  try{
   const response=await fetch(base+"/tv-schedule?date="+date+"&days=8",{
    method:"GET",headers:{Accept:"application/json"},signal:AbortSignal.timeout(12000),
   });
   if(!response.ok){await response.body?.cancel().catch(()=>{});continue;}
   const guide=await readLimitedJson(response,{limit:4*1024*1024,fallback:null});
   // B2-6: a stale guide must not mark mappings freshly verified.
   const guideAge=Date.now()-Date.parse(guide?.updated_at||'');
   if(guide?.ok===true&&Array.isArray(guide.channels)&&guide.channels.length>0&&
      Number.isFinite(guideAge)&&guideAge>=-600000&&guideAge<=18*3600000){
    guideCache={until:Date.now()+60000,guide};return guide;
   }
  }catch{ /* Another fixed NCA public guide relay may still work. */ }
 }
 throw new Error("NCA public TV schedule currently unavailable");
}
async function recordRun(admin:any,result:any,counts:any){
 await admin.from("nca_epg_auto_sync_runs").insert({
  result,guide_channels:counts.guideChannels||0,guide_matches:counts.candidates||0,
  mapped:counts.mapped||0,added_lines:counts.addedLines||0,
 });
}
async function reconcile(req:any,admin:any,body:any){
 const now=new Date();
 const dryRun=body?.dry_run===true;
 const selectedId=typeof body?.match_id==="string"?body.match_id:null;
 if(selectedId&&!/^[0-9a-f]{8}-[0-9a-f-]{27}$/i.test(selectedId))
  return json({error:"Invalid match ID"},400);
 const guide=await guideFromNCA(now);
 const [matches,channels,lines,links]=await Promise.all([
  checkedPages(()=>admin.from("matches")
   .select("id,home_team,away_team,kickoff_at,publish_state,is_active,deleted_at")
   .eq("is_active",true).eq("publish_state","published").is("deleted_at",null)
   .gte("kickoff_at",new Date(now.getTime()-90*60000).toISOString())
   .lte("kickoff_at",new Date(now.getTime()+8*86400000).toISOString()),
   "Match list",2000),
  checkedPages(()=>admin.from("channels").select("id,name,epg_id,epg_source,is_active").eq("is_active",true),"Channel list"),
  // Key material is never selected: keyless lines are filtered in SQL.
  checkedPages(()=>admin.from("channel_lines")
   .select("id,channel_id,label,stream_type,stream_url,referer,origin,is_active,sort_order")
   .eq("is_active",true).neq('configuration_status','requires_drm')
   .is("key_id",null).is("key_data",null),"Channel lines"),
  checkedPages(()=>admin.from("stream_links").select("id,match_id,channel_line_id,sort_order")
   .not("channel_line_id","is",null),"Existing match links"),
 ]);
 const matchRows=selectedId?matches.filter((m:any)=>m.id===selectedId):matches;
 const candidates=findVerifiedGuideMatches(matchRows,guide,channels,now).slice(0,350);
 const directByChannel=new Map();
 for(const line of lines){
  if(!isAuthorizedKeylessLine(line))continue;
  if(!directByChannel.has(line.channel_id))directByChannel.set(line.channel_id,[]);
  directByChannel.get(line.channel_id).push(line);
 }
 const existing=new Set(links.map((l:any)=>l.match_id+":"+l.channel_line_id));
 const latestSort=new Map();
 for(const link of links)latestSort.set(link.match_id,Math.max(latestSort.get(link.match_id)||0,Number(link.sort_order)||0));
 const summary={ok:true,dryRun,guideChannels:guide.channels.filter((ch:any)=>ch.matchedEPG===true).length,
  candidates:candidates.length,mapped:0,eligibleDirectLines:0,addedLines:0,skippedProtected:0,
  unmatchedMatches:matchRows.length-new Set(candidates.map(c=>c.match_id)).size};
 const guideUpdatedAt=Number.isFinite(Date.parse(guide.updated_at))?
  new Date(guide.updated_at).toISOString():now.toISOString();
 const mappingRows:any[]=[];
 const pendingLinks:any[]=[];
 for(const item of candidates){
  const possible=directByChannel.get(item.channel_id)||[];
  if(!possible.length){summary.skippedProtected++;continue;} // B3-28 mapped only with lines
  summary.mapped++;
  if(!dryRun)mappingRows.push({
    match_id:item.match_id,channel_id:item.channel_id,
    programme_title:item.programme_title,programme_start:item.programme_start,
    guide_updated_at:guideUpdatedAt,last_verified_at:now.toISOString(),
  });
  const c=channels.find(c=>c.id===item.channel_id);
  for(const line of possible.slice(0,5)){
   const key=item.match_id+":"+line.id;
   if(existing.has(key))continue;
   summary.eligibleDirectLines++;
   if(dryRun)continue;
   const n=(latestSort.get(item.match_id)||0)+1;
   latestSort.set(item.match_id,n);existing.add(key);
   pendingLinks.push({
    match_id:item.match_id,channel_id:item.channel_id,channel_line_id:line.id,
    label:(c?.name||"TV Channel").slice(0,85)+(line.label?" • "+String(line.label).slice(0,32):""),
    resolution:String(line.label||"Auto EPG").slice(0,90),
    stream_type:line.stream_type||"auto",
    stream_url:line.stream_url,referer:line.referer||null,origin:line.origin||null,
    key_id:null,key_data:null,use_webview:false,send_notification:false,
    is_active:true,sort_order:n,
   });
  }
 }
 // B2-7/B-22: chunk insert + provenance in one transactional RPC;
 // a unique violation falls back row-by-row so one duplicate cannot
 // skip the other 99. Pre-migration fallback keeps the old path.
 const insertChunk=async(chunk:any[]):Promise<number>=>{
  const rpc=await admin.rpc("insert_auto_match_links",{p_links:chunk});
  if(!rpc.error)return Number(rpc.data)||0;
  if(rpc.error.code==="23505"){
   let added=0;
   for(const row of chunk){
    const one=await admin.rpc("insert_auto_match_links",{p_links:[row]});
    if(one.error&&one.error.code!=="23505")
     throw new Error("Safe direct TV match attachment failed");
    added+=Number(one.data)||0;
   }
   return added;
  }
  if(!["PGRST202","42883"].includes(rpc.error.code||""))
   throw new Error("Safe direct TV match attachment failed");
  const {data,error}=await admin.from("stream_links").insert(chunk).select("id,match_id,channel_line_id");
  if(error){
   if(error.code!=="23505")throw new Error("Safe direct TV match attachment failed");
   let added=0;
   for(const row of chunk){
    const one=await admin.from("stream_links").insert(row).select("id,match_id,channel_line_id");
    if(one.error&&one.error.code!=="23505")
     throw new Error("Safe direct TV match attachment failed");
    const provenance=(one.data||[]).map((r:any)=>({stream_link_id:r.id,match_id:r.match_id,channel_line_id:r.channel_line_id}));
    if(provenance.length){
     const {error:provenanceError}=await admin.from("nca_epg_auto_stream_links").insert(provenance);
     if(provenanceError){
      await admin.from("stream_links").delete().in("id",provenance.map((r:any)=>r.stream_link_id));
      throw new Error("Automatic link provenance failed");
     }
    }
    added+=(one.data||[]).length;
   }
   return added;
  }
  const provenance=(data||[]).map((row:any)=>({stream_link_id:row.id,match_id:row.match_id,channel_line_id:row.channel_line_id}));
  if(provenance.length){
   const {error:provenanceError}=await admin.from("nca_epg_auto_stream_links").insert(provenance);
   if(provenanceError){
    await admin.from("stream_links").delete().in("id",provenance.map((r:any)=>r.stream_link_id));
    throw new Error("Automatic link provenance failed");
   }
  }
  return (data||[]).length;
 };
 for(let i=0;i<pendingLinks.length;i+=100){
  summary.addedLines+=await insertChunk(pendingLinks.slice(i,i+100));
 }
 for(let i=0;i<mappingRows.length;i+=100){
  const {error}=await admin.from("nca_epg_auto_match_channels")
   .upsert(mappingRows.slice(i,i+100),{onConflict:"match_id,channel_id"});
  if(error)throw new Error("EPG mapping update failed");
 }
 await recordRun(admin,dryRun?"dry_run":"ok",summary);
 return json(summary);
}
let autoMatchRunning=false;
Deno.serve(async req=>{
 if(req.method!=="POST")return json({error:"POST only"},405);
 const url=Deno.env.get("SUPABASE_URL"),key=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
 if(!url||!key)return json({error:"Server not configured"},503);
 const admin=createClient(url,key,{auth:{persistSession:false,autoRefreshToken:false}});
 const actor=await authorize(req,admin);
 if(!actor)return json({error:"Admin authorization required"},403);
 // B-22: per-admin rate limit (cron pulse exempt).
 if(actor!=="cron"&&!allowRate("auto-match-admin",actor,6))
  return json({error:"Too many auto-match requests"},429);
 let body;
 try{body=await readLimitedJson(req,{limit:65536,strict:true,allowEmpty:true,fallback:{}});}
 catch(error:any){return json({error:"Invalid auto-match request"},error?.status||400);}
 // B-22: dry_run never takes the lease (cannot block cron reconcile).
 if(body?.dry_run===true){
  try{return await reconcile(req,admin,body);}
  catch{return json({error:"Could not verify TV guide or sync match channels. No existing lines were removed."},503);}
 }
 // Overlap lease (B2-25): DB lease when the migration is applied, plus an
 // in-isolate guard. A busy lease is a clean no-op, not duplicate work.
 if(autoMatchRunning)return json({ok:true,skipped:true,reason:"already_running"});
 autoMatchRunning=true; // B3-28 flag before any await
 const leaseOwner=crypto.randomUUID();
 const lease=await admin.rpc("claim_maintenance_lease",{p_name:"auto-match-channels",p_owner:leaseOwner,p_ttl_seconds:180})
  .then((r:any)=>r.error?null:r.data,()=>null);
 if(lease!==true){autoMatchRunning=false; // fail closed on lease error
  return json({ok:true,skipped:true,reason:"lease_unavailable"});}
 // B-22: lease heartbeat (same-owner reclaim extends expiry).
 const heartbeat=setInterval(()=>{
  admin.rpc("claim_maintenance_lease",{p_name:"auto-match-channels",p_owner:leaseOwner,p_ttl_seconds:180})
   .then(()=>{},()=>{});
 },60000);
 try{return await reconcile(req,admin,body);}
 catch{
  await recordRun(admin,"error",{}).catch(()=>{});
  return json({error:"Could not verify TV guide or sync match channels. No existing lines were removed."},503);
 }finally{
  clearInterval(heartbeat);
  autoMatchRunning=false;
  if(lease===true)await admin.rpc("release_maintenance_lease",{p_name:"auto-match-channels",p_owner:leaseOwner}).then(()=>{},()=>{});
 }
});
