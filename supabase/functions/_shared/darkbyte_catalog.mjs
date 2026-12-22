// Read only the repository's published data. Never download its private
// builders, execute provider JavaScript, or call token/license APIs.
import {readRepositoryTrees} from './repository_trees.mjs';
import {publishedEventMeta} from './github_source_formats.mjs';
const RAW='https://raw.githubusercontent.com/darkbyteprojects/iptv_png/';
const clean=value=>String(value??'').replace(/<[^>]*>/g,' ').replace(/[\u0000-\u001f\u007f]/g,' ').replace(/\s+/g,' ').trim();
const identity=value=>clean(value).normalize('NFKC').toLowerCase();
export async function sourceHash(value){
 const bytes=await crypto.subtle.digest('SHA-256',new TextEncoder().encode(value));
 return [...new Uint8Array(bytes)].map(b=>b.toString(16).padStart(2,'0')).join('');
}
export function publicSourceUrlMedia(value,{httpsOnly=false}={}){ // B3-39 media policy: URL object, media ports
 if(typeof value!=='string'||value.length>4096||/[\r\n]/.test(value))return null;
 try{
  const u=new URL(value.trim().replace(/&amp;/g,'&'));
  if(!(httpsOnly?u.protocol==='https:':['http:','https:'].includes(u.protocol))||u.username||u.password)return null;
  const host=u.hostname.replace(/^\[|\]$/g,'').toLowerCase().replace(/\.+$/,''); // B2-2 trailing-dot private host
  // B2-21: no single-label/intranet names, pseudo-TLDs, or arbitrary ports.
  // Only standard web ports plus the media ports these public catalogues
  // actually use (7059/7060 relays, common streaming 8000/8080/8443/8888).
  const MEDIA_PORTS=new Set(['','80','443','1935','554','7000','7059','7060','8000','8080','8081','8443','8888']);
  if(!MEDIA_PORTS.has(u.port))return null;
  if(host.includes(':')||/(^|\.)(localhost|local|internal|invalid|test|example|onion|lan|home|corp|alt|arpa)$/.test(host))return null;
  if(!/^\d+\.\d+\.\d+\.\d+$/.test(host)&&!host.includes('.'))return null;
  if(/^\d+\.\d+\.\d+\.\d+$/.test(host)){
   const [a,b,c]=host.split('.').map(Number);
   if(a===0||a===10||a===127||a>=224||a===169&&b===254||a===172&&b>=16&&b<=31||
      a===192&&b===168||a===100&&b>=64&&b<=127||a===192&&b===0&&c<=2||
      a===198&&b===51&&c===100||a===203&&b===0&&c===113||a===198&&(b===18||b===19))return null;
  }
  return u;
 }catch{return null;}
}
function enabled(row){return row&&row.visible!==false&&![0,'0',false].includes(row.publish);}
export function configuration(item){
 const raw=item?.link??item?.url??item?.stream_url;
 if(typeof raw!=='string')return null;
 const [address,...extras]=raw.split('|');const media=publicSourceUrlMedia(address);
 if(!media)return null;
 const params=new URLSearchParams(extras.join('|'));
 const headers={};for(const [key,value] of params){
  const field=key.toLowerCase();if(field==='referer'||field==='referrer')headers.referer=value;
  if(field==='origin')headers.origin=value;
 }
 for(const field of ['referer','origin']){
  const declared=item[field]??item.headers?.[field]??item.headers?.[field==='referer'?'Referer':'Origin'];
  if(typeof declared==='string')headers[field]=declared;
  const parsed=publicSourceUrlMedia(headers[field]);
  headers[field]=parsed?(field==='origin'?parsed.origin:parsed.href):null;
  if(headers[field]?.length>2048)return null;
 }
 const ext=media.pathname.match(/\.(m3u8|mpd|mp4|flv)(?:$|\/)/i)?.[1]?.toLowerCase();
 if(/\.(html?|js)$/i.test(media.pathname)||item.webLink===address)return null;
 const explicitPair=item.key_id&&item.key_data?`${item.key_id}:${item.key_data}`:'';
 const pair=[item.api,item.clearKey,explicitPair]
  .map(value=>typeof value==='string'?value.match(/^([a-f\d]{32}):([a-f\d]{32})$/i):null).find(Boolean);
 if((item.type==='1'||item.type===1)&&!pair)return null;
 return {stream_url:media.href,stream_type:pair?'dash':({m3u8:'hls',mpd:'dash',mp4:'mp4',flv:'flv'}[ext]||'auto'),
  referer:headers.referer,origin:headers.origin,key_id:pair?.[1]||null,key_data:pair?.[2]||null};
}
function formats(row){
 const candidates=[row.resolved_streams,row.streams,row.formats];
 return candidates.find(list=>Array.isArray(list)&&list.some(item=>item&&typeof item==='object'&&(item.link||item.url||item.stream_url)))||[];
}
export async function parseDarkbyteFile(path,payload,stats=null){
 if(!/^provider_[1-6]\/(?:[a-zA-Z0-9_-]+\.json|categories\/[a-zA-Z0-9_-]+\.json)$/.test(path))
  throw new Error('Invalid published channel data.');
 // The publisher encrypts some exports as {"data":"<ciphertext>"} (e.g.
 // provider_6/live_events.json since 2026-12-19). That file is unreadable
 // by design, not a sync failure: skip it so the rest of the catalog is
 // not reported partial forever. Its stale entries are dropped.
 if(payload&&!Array.isArray(payload)&&typeof payload==='object'&&typeof payload.data==='string'){
  // B2-41: count the expected encrypted skip so an all-encrypted format
  // change is distinguishable from ordinary stale-entry dropping.
  if(stats){stats.encrypted_skipped=(stats.encrypted_skipped||0)+1;(stats.encrypted_paths??=[]).push(path);}
  return [];
 }
 if(!Array.isArray(payload))throw new Error('Invalid published channel data.');
 const provider=Number(path.match(/^provider_(\d)/)[1]);
 const kind=/highlight/i.test(path)?'video':/live_events/i.test(path)?'event':'channel';
 const groups=new Map();
 for(const row of payload){
  if(!enabled(row))continue;
  const event=row.teamA&&row.teamB?clean(row.teamA.name)+' vs '+clean(row.teamB.name):null;
  const parent=clean(event||row.title||row.name);if(!parent)continue;
  if(row.playlist_url){
   const target=publicSourceUrlMedia(row.playlist_url);if(!target)continue;
   const id='db:p'+provider+':playlist:'+(await sourceHash(target.href)).slice(0,28);
   groups.set(id,{id,provider,kind:'playlist',name:parent.slice(0,120),category:'Playlists',
    image_url:publicSourceUrlMedia(row.image||row.logo,{httpsOnly:true})?.href||null,
    source_file:path,playlist_url:target.href,streams:[],unsupported_count:0});
   continue;
  }
  const category=clean(row.cat||row.category||(/sports|channels/.test(path)?'Sports':path.match(/categories\/([^/]+)\.json$/)?.[1]||'General TV')).slice(0,80);
  const original=formats(row);
  if(!original.length){
   const id='db:p'+provider+':'+kind+':'+(await sourceHash(provider+':'+kind+':'+identity(parent)+':'+clean(row.date))).slice(0,28);
   groups.set(id,{id,provider,kind,name:parent.slice(0,120),category,
    image_url:publicSourceUrlMedia(row.image||row.logo||row.eventLogo,{httpsOnly:true})?.href||null,
    source_file:path,streams:[],unsupported_count:1,event_meta:kind==='event'?publishedEventMeta(row):{}});
  }
  for(const [index,item] of original.entries()){
   if(!enabled(item))continue;
   const label=clean(item.title||item.name||parent).slice(0,120);
   const base=[provider,kind,identity(parent),kind==='event'?clean(row.date)+' '+clean(row.time):'',identity(label)].join(':');
   const id='db:p'+provider+':'+kind+':'+(await sourceHash(base)).slice(0,28);
   const entry=groups.get(id)||{id,provider,kind,name:(kind==='event'?parent+' • '+label:label).slice(0,120),category,
    image_url:publicSourceUrlMedia(item.logo||row.image||row.logo||row.eventLogo,{httpsOnly:true})?.href||null,
    source_file:path,streams:[],unsupported_count:0,event_meta:kind==='event'?publishedEventMeta(row):{}};
   const config=configuration(item);
   // B2-24: identity is URL+type+headers+key, so a rotated-key line
   // with the same URL is not dropped as a duplicate.
   const lineIdentity=c=>JSON.stringify([c.stream_url,c.stream_type,c.referer,c.origin,c.key_id,c.key_data]);
   if(config&&entry.streams.length<20&&!entry.streams.some(line=>lineIdentity(line)===lineIdentity(config))){
    const lineId=(await sourceHash(identity(label)+':'+config.stream_type+':'+entry.streams.length)).slice(0,24);
    entry.streams.push({id:lineId,label:label.slice(0,100),...config});
   }else if(!config)entry.unsupported_count++;
   groups.set(id,entry);
  }
 }
 return [...groups.values()];
}
export async function readJson(target,{fetcher,signal,limit=3*1024*1024}){
 const controller=new AbortController(),timer=setTimeout(()=>controller.abort(),9000);
 try{
  const response=await fetcher(target,{redirect:'manual',signal:AbortSignal.any([signal,controller.signal]),
   headers:{Accept:'application/json','User-Agent':'NCA-Public-Channel-Sync/1.0'}});
  if(!response.ok){await response.body?.cancel().catch(()=>{});throw Object.assign(new Error('Published channel source unavailable.'),{code:'source_http_'+response.status});}
  const reader=response.body?.getReader();if(!reader)throw new Error('Empty channel source.');
  const chunks=[];let size=0;
  try{while(true){const {done,value}=await reader.read();if(done)break;size+=value.length;
   if(size>limit)throw new Error('Channel source exceeds size limit.');chunks.push(value);}}
  finally{await reader.cancel().catch(()=>{});}
  const bytes=new Uint8Array(size);let at=0;for(const value of chunks){bytes.set(value,at);at+=value.length;}
  return JSON.parse(new TextDecoder().decode(bytes));
 }finally{clearTimeout(timer);controller.abort();}
}
export function isDarkbyteHighlightPath(path){return /highlight/i.test(String(path||''));}
export async function fetchDarkbyteCatalog({fetcher=fetch,revision=null,tree:providedTree=null,includeHighlights=true,signal=null}={}){
 const controller=new AbortController(),timer=setTimeout(()=>controller.abort(),28000);
 if(signal)signal.addEventListener('abort',()=>controller.abort(),{once:true}); // B3-41 caller deadline
 try{
  const options={fetcher,signal:controller.signal};
  const [tree]=providedTree?[providedTree]:await readRepositoryTrees(['darkbyteprojects/iptv_png'],options);const sha=tree.sha;
  if(!/^[a-f\d]{40}$/.test(sha||''))throw new Error('Invalid source revision.');
  if(revision===sha)return {revision:sha,unchanged:true,entries:[],complete:true};
  if(tree?.truncated||!Array.isArray(tree?.tree))throw new Error('Incomplete channel source tree.');
  const paths=tree.tree.filter(item=>item.type==='blob'&&/^provider_[1-6]\/(?:[a-zA-Z0-9_-]+\.json|categories\/[a-zA-Z0-9_-]+\.json)$/.test(item.path))
   .filter(item=>includeHighlights||!isDarkbyteHighlightPath(item.path))
   .map(item=>item.path).sort((a,b)=>Number(a.includes('/categories/'))-Number(b.includes('/categories/'))||a.localeCompare(b));
  if(!paths.length||paths.length>250)throw new Error('Invalid channel source file list.');
  const entries=new Map(),files=new Array(paths.length);let next=0;const failedPaths=[];
  const parseStats={encrypted_skipped:0,encrypted_paths:[]};
  await Promise.all(Array.from({length:5},async()=>{
   while(next<paths.length&&!controller.signal.aborted){const index=next++,path=paths[index];
    try{
     const payload=await readJson(RAW+sha+'/'+path,options);
     files[index]=await parseDarkbyteFile(path,payload,parseStats);
    }catch{failedPaths.push(path);}
   }
  }));
  // Merge in repository-path order, not HTTP completion order. Signed URL
  // rotations must never reorder a selected channel's managed line IDs.
  for(const parsed of files){
   for(const entry of parsed||[]){
      const old=entries.get(entry.id);
      if(!old)entries.set(entry.id,entry);
      else for(const line of entry.streams)if(!old.streams.some(item=>
       JSON.stringify([item.stream_url,item.stream_type,item.referer,item.origin,item.key_id,item.key_data])===
       JSON.stringify([line.stream_url,line.stream_type,line.referer,line.origin,line.key_id,line.key_data]))){
       old.streams.push({...line,id:(await sourceHash(identity(line.label)+':'+line.stream_type+':'+old.streams.length)).slice(0,24)});
      }
     }
   }
  if(parseStats.encrypted_skipped>0)console.warn('Darkbyte encrypted exports skipped',{count:parseStats.encrypted_skipped,paths:parseStats.encrypted_paths});
  if(!entries.size||controller.signal.aborted)throw new Error('Published channel data unavailable.');
  const list=[...entries.values()].sort((a,b)=>a.id.localeCompare(b.id));
  return {revision:sha,unchanged:false,entries:list,complete:failedPaths.length===0,failed_files:failedPaths.length,failed_paths:failedPaths.sort(),encrypted_skipped_files:parseStats.encrypted_skipped,encrypted_skipped_paths:parseStats.encrypted_paths.sort()};
 }finally{clearTimeout(timer);controller.abort();}
}

// Back-compat alias; new code should name the policy explicitly.
export const publicSourceUrl = publicSourceUrlMedia;
