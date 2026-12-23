// Browser Run / Chrome DevTools Protocol (CDP) media request observer.
// No Puppeteer dependency. Never reads network request headers, cookies,
// Authorization values, response bodies, DRM keys or browser credentials.
// It observes only URLs of public media requests while loading authorized pages.
import { classifyStream, rejectTarget, verifiedAdmin, readScanBody } from "./website_stream_scanner.mjs";

const MAX_SCAN_MS = 9500;
// Shared constructor for the fake internal origins below (Cache API
// budget key, Browser Run binding endpoint): never real hosts.
const invalidUrl = (host, path = "") => "https://" + host + ".invalid" + path;
// B2-22: global daily Browser Run budget per isolate (no KV writes).
// Env BROWSER_DAILY_BUDGET overrides; default is deliberately small.
let browserBudgetDay = "";
let browserBudgetUsed = 0;
async function claimBrowserBudget(env) {
  // B2-34: SOFT cap with no KV write added; day boundary is
  // Asia/Yangon so the local day is not split by UTC midnight. The
  // in-isolate count is backed by a Cache API counter shared by all
  // isolates in the colo (cache puts are not KV writes), so isolate
  // churn no longer multiplies the daily allowance; the higher of
  // the two counts wins and any cache failure falls back to the
  // in-isolate count alone. Still soft: another colo, or an evicted
  // cache entry, can each grant a fresh allowance.
  const yangonNow = Date.now() + 6.5 * 3600000;
  const day = new Date(yangonNow).toISOString().slice(0, 10);
  if (day !== browserBudgetDay) { browserBudgetDay = day; browserBudgetUsed = 0; }
  const cap = Number(env.BROWSER_DAILY_BUDGET) > 0
    ? Math.min(1000, Math.floor(Number(env.BROWSER_DAILY_BUDGET))) : 100;
  const cacheKey = new Request(invalidUrl("browser-budget", "/" + day));
  let shared = 0;
  try {
    const hit = await caches.default.match(cacheKey);
    if (hit) shared = Math.max(0, Math.floor(Number(await hit.text())) || 0);
  } catch { /* Cache API unavailable (tests/local): in-isolate only */ }
  const used = Math.max(browserBudgetUsed, shared);
  if (used >= cap) {
    browserBudgetUsed = used;
    console.warn(JSON.stringify({event:"browser_run_daily_budget_exhausted",day,cap}));
    return false;
  }
  browserBudgetUsed = used + 1;
  try {
    const secondsToMidnight = Math.max(60,
      Math.floor((86400000 - (yangonNow % 86400000)) / 1000));
    await caches.default.put(cacheKey, new Response(
      String(browserBudgetUsed),
      {headers:{"Cache-Control":"public, max-age=" + secondsToMidnight}}));
  } catch { /* in-isolate count above still applies */ }
  return true;
}
const FIRST_MEDIA_GRACE_MS = 3000;
const MAX_RESULTS = 30;

function response(payload,status=200) {
  return new Response(JSON.stringify(payload),{status,headers:{
    "Content-Type":"application/json",
    "Access-Control-Allow-Origin":"*",
    "Access-Control-Allow-Headers":"Authorization,Content-Type",
    "Cache-Control":"no-store",
    "Referrer-Policy":"no-referrer",
    "X-Content-Type-Options":"nosniff",
  }});
}

// Browser media discovery never fetches the observed HLS URLs itself.
// Observe HTTPS HLS on the provider's public media port without allowing
// that port for website scanning, redirects or server-side fetches. This
// function only examines URLs already emitted by the authorized browser.
function observedPublicMediaUrl(rawUrl) {
  const standard=rejectTarget(rawUrl);
  if(standard)return standard;
  try {
    const url=new URL(rawUrl);
    if(url.protocol!=="https:" || url.port!=="7059")return null;
    const originCheck=new URL(url.href);
    originCheck.port="";
    // Reuse the scanner's public-host, credential and hash restrictions.
    return rejectTarget(originCheck.href) ? url : null;
  } catch {return null;}
}

export function browserMediaType(rawUrl,mime="") {
  const observed=observedPublicMediaUrl(rawUrl);
  if(!observed)return null;
  const direct=classifyStream(rawUrl) ||
    (observed.port==="7059" && /\.m3u8$/i.test(observed.pathname) ? "hls" : null);
  if(direct)return direct;
  const normalized=String(mime||"").toLowerCase().split(";")[0].trim();
  if(["application/vnd.apple.mpegurl","application/x-mpegurl","audio/mpegurl","audio/x-mpegurl"].includes(normalized))return "hls";
  if(normalized==="application/dash+xml")return "dash";
  if(normalized==="video/mp4")return "mp4";
  return null;
}

export function createMediaCollector(pageUrl){
  const page=rejectTarget(pageUrl);
  if(!page)throw new Error("Invalid public page URL.");
  const found=new Map();
  return {
    observe(url,mime="",documentUrl=""){
      if(found.size>=MAX_RESULTS)return;
      const safe=observedPublicMediaUrl(url);
      const type=browserMediaType(url,mime);
      if(!safe||!type)return;
      const document=rejectTarget(documentUrl);
      if(found.has(safe.href) && !document)return;
      const context=document||page;
      // B-36: referer is origin+path only; query tokens never stored.
      found.set(safe.href,{
        url:safe.href,type,
        referer:context.origin + context.pathname,origin:context.origin,
      });
    },
    get links(){return [...found.values()];},
  };
}

// A minimal CDP client. Single listener for events and command responses;
// bounded command deadlines prevent sessions from getting stuck.
export function cdpClient(socket, timeoutMs=6000){
  const pending=new Map();
  const listeners=new Set();
  let nextId=0;
  const receive=event=>{
    let msg;
    try {msg=JSON.parse(event.data);} catch {return;}
    if(typeof msg.id==="number" && pending.has(msg.id)){
      const row=pending.get(msg.id);pending.delete(msg.id);
      clearTimeout(row.timer);
      if(msg.error)row.reject(new Error(String(msg.error.message||"CDP error")));
      else row.resolve(msg.result||{});
    } else if(msg.method) {
      for(const fn of listeners){
        try{fn(msg);}catch{/* keep observing other requests */}
      }
    }
  };
  socket.addEventListener("message",receive);
  socket.addEventListener("close",()=>{
    for(const row of pending.values()){
      clearTimeout(row.timer);row.reject(new Error("Browser connection closed."));
    }
    pending.clear();
  });
  return {
    onEvent(callback){listeners.add(callback);return ()=>listeners.delete(callback);},
    send(method,params={},sessionId=null){
      return new Promise((resolve,reject)=>{
        const id=++nextId;
        const timer=setTimeout(()=>{pending.delete(id);reject(new Error("Browser command timed out."));},timeoutMs);
        pending.set(id,{resolve,reject,timer});
        try{
          socket.send(JSON.stringify({
            id,method,params,
            ...(sessionId?{sessionId}:{}),
          }));
        }catch(error){clearTimeout(timer);pending.delete(id);reject(error);}
      });
    },
    close(){socket.removeEventListener("message",receive);listeners.clear();},
  };
}

export async function captureBrowserMedia(env,pageUrl,{
  launch=null,
  delay=(ms)=>new Promise(resolve=>setTimeout(resolve,ms)),
  signal=null,
}={}){
  const target=rejectTarget(pageUrl);
  if(!target)throw new Error("Invalid public HTTP(S) page URL.");
  if(!env.BROWSER && !launch)throw new Error("Browser Run is not configured.");
  const collector=createMediaCollector(target.href);
  const requestDocuments=new Map();
  // Bounded diagnostic counts only. Do not store visited subresource URLs,
  // cookies, Authorization headers or response bodies.
  const diagnostics={
    requestsObserved:0,
    responsesObserved:0,
    pageResponses:0,
    pageHttpStatus:null,
    navigationConfirmed:false,
    htmlVideoElements:null,
    iframeElements:null,
    videoPlayAttempts:0,
    deniedDocumentResponses:0,
    failedMediaResponses:0,
    confirmedMediaResponses:0,
    iframeTargetsObserved:0,
  };
  const browser=env.BROWSER;
  let session=null, socket=null, cdp=null;
  try {
    // One short session, no reuse, and always close even after errors.
    session=await (launch ? launch() : browser.launch({targets:true}));
    let connection=session;
    // Use a page-target connection when a page target is available.
    const pageTarget=(session.targets||[]).find(t=>t.type==="page");
    if(pageTarget && browser?.connectSession){
      connection=await browser.connectSession(session.sessionId,{targetId:pageTarget.id});
    }
    const res=await connection.webSocket.fetch(invalidUrl("browser-binding"),{
      headers:{Upgrade:"websocket"},
    });
    if(!res.webSocket)throw new Error("Browser Run did not open DevTools.");
    socket=res.webSocket;
    socket.accept();
    cdp=cdpClient(socket,5000);
    cdp.onEvent(msg=>{
      // Cross-origin iframe players can run as out-of-process frame targets.
      // Observe their network requests too, without reading request headers.
      if(msg.method==="Target.attachedToTarget"){
        const id=msg.params?.sessionId;
        const type=msg.params?.targetInfo?.type;
        if(id && (type==="iframe" || type==="page")){
          if(type==="iframe")diagnostics.iframeTargetsObserved=Math.min(1000,diagnostics.iframeTargetsObserved+1);
          void cdp.send("Network.enable",{maxPostDataSize:0},id)
            .catch(()=>{ /* OOPIF may disappear during navigation. */ });
        }
        return;
      }
      if(msg.method==="Network.requestWillBeSent"){
        diagnostics.requestsObserved=Math.min(10000,diagnostics.requestsObserved+1);
        // Observe URL only; never inspect request.headers or Cookie.
        const key=(msg.sessionId||'main')+':'+msg.params?.requestId;
        const document=rejectTarget(msg.params?.documentURL||'');
        if(document && requestDocuments.size<300)requestDocuments.set(key,document.href);
        // A request alone is not proof of access: 401/403 media must not
        // be returned as a detected stream. Wait for responseReceived.
      }else if(msg.method==="Network.responseReceived"){
        diagnostics.responsesObserved=Math.min(10000,diagnostics.responsesObserved+1);
        const status=Number(msg.params?.response?.status);
        const validStatus=Number.isInteger(status)&&status>=100&&status<=599;
        if(msg.params?.type==="Document"){
          diagnostics.pageResponses=Math.min(1000,diagnostics.pageResponses+1);
          // Only numeric status and bounded counts; never response bodies.
          if(validStatus)diagnostics.pageHttpStatus=status;
          if(status===401||status===403)diagnostics.deniedDocumentResponses++;
        }
        const key=(msg.sessionId||'main')+':'+msg.params?.requestId;
        const mediaUrl=msg.params?.response?.url||"";
        const mediaType=browserMediaType(mediaUrl,msg.params?.response?.mimeType||"");
        if(mediaType && validStatus && status>=200 && status<300) {
          const before=collector.links.length;
          collector.observe(mediaUrl,msg.params?.response?.mimeType||"",requestDocuments.get(key)||"");
          if(collector.links.length>before)
            diagnostics.confirmedMediaResponses=Math.min(1000,diagnostics.confirmedMediaResponses+1);
        }else if(mediaType && validStatus && status>=400){
          diagnostics.failedMediaResponses=Math.min(1000,diagnostics.failedMediaResponses+1);
        }
        requestDocuments.delete(key);
      }else if(msg.method==="Page.frameNavigated" && !msg.params?.frame?.parentId) {
        diagnostics.navigationConfirmed=true;
      }
    });
    // Best-effort inspection of out-of-process iframe requests. The browser
    // may not support auto-attach on all target configurations.
    try {
      await cdp.send("Target.setAutoAttach",{
        autoAttach:true,waitForDebuggerOnStart:false,flatten:true,
      });
    } catch { /* Keep top-level frame monitoring available. */ }
    await cdp.send("Network.enable",{maxPostDataSize:0});
    await cdp.send("Page.enable");
    const navigation=await cdp.send("Page.navigate",{url:target.href});
    if(navigation?.errorText) {
      // Do not return the original error URL or any sensitive page data.
      throw new Error("Browser page navigation failed.");
    }
    // B-36: abort signal stops the session instead of racing past it.
    const aborted=()=>signal?.aborted;
    await delay(1600);
    if(aborted())throw new Error("Browser scan deadline exceeded.");
    // Read only safe page structure counters. This helps distinguish
    // an iframe-only/custom player from an HTML5 video page.
    try {
      const result=await cdp.send("Runtime.evaluate",{
        expression:"(()=>({videos:document.querySelectorAll('video').length,frames:document.querySelectorAll('iframe').length}))()",
        returnByValue:true,
        awaitPromise:false,
      });
      const v=result?.result?.value;
      if(Number.isInteger(v?.videos))diagnostics.htmlVideoElements=Math.min(1000,v.videos);
      if(Number.isInteger(v?.frames))diagnostics.iframeElements=Math.min(1000,v.frames);
    }catch{/* A blocked document may prevent DOM inspection. */}
    // Only trigger native HTML5 video elements, not third-party player
    // buttons, login flows, cookie prompts or arbitrary page clicks.
    try {
      const result=await cdp.send("Runtime.evaluate",{
        expression:"(()=>{let n=0;for(const v of document.querySelectorAll('video')){n++;try{v.muted=true;v.play().catch(()=>{});}catch(_){}}return n;})()",
        returnByValue:true,
        awaitPromise:false,
      });
      const attempts=Number(result?.result?.value);
      if(Number.isInteger(attempts)&&attempts>=0)
        diagnostics.videoPlayAttempts=Math.min(1000,attempts);
    }catch{/* Browser observation still continues if script execution fails. */}
    // Return promptly after an initial media URL is observed, while giving
    // a brief grace period for variant playlists. If no media is seen, keep
    // observing until the bounded scan window ends.
    let elapsed=1600;
    while(elapsed<MAX_SCAN_MS && !aborted()){
      const step=Math.min(700,MAX_SCAN_MS-elapsed);
      await delay(step);
      elapsed+=step;
      if(collector.links.length>0 && elapsed>=FIRST_MEDIA_GRACE_MS)break;
    }
    const note=collector.links.length
      ?"Media URLs observed from successful browser responses. Playback and expiry are not guaranteed."
      :diagnostics.deniedDocumentResponses>0
        ?"A page or embedded player returned HTTP 401/403. Browser inspection cannot confirm media access; normal site authorization may be required."
        :diagnostics.failedMediaResponses>0
          ?"Media requests returned HTTP errors. No successfully loaded HLS/DASH/MP4 URL was confirmed."
          :diagnostics.requestsObserved===0
            ?"No page network requests were observed. Navigation or the browser target may be blocked."
            :diagnostics.htmlVideoElements===0&&diagnostics.iframeElements>0
          ?"The page made network requests but contains iframe players. The stream may load in a separate frame or require a Play click."
          :diagnostics.htmlVideoElements===0
            ?"The page made network requests but no HTML5 video element was found. A custom player or user interaction may be required."
            :"The browser observed requests, but none identified as HLS/DASH/MP4. Playback might need user interaction, authorization or DRM.";
    return {
      ok:true,mode:"browser",count:collector.links.length,links:collector.links,
      partial:false,diagnostics,notes:note,
    };
  } finally {
    try{cdp?.close();}catch{}
    try{socket?.close();}catch{}
    if(session?.sessionId && browser?.closeSession){
      try{await Promise.race([browser.closeSession(session.sessionId),
        new Promise(resolve=>setTimeout(resolve,3000))]);}catch{} // B3-37 close deadline
    }
  }
}

export async function handleBrowserStreamScan(request,env,{fetchImpl=fetch,allowRequest=null,capture=captureBrowserMedia}={}){
  if(request.method!=="POST")return response({error:"POST required."},405);
  if (allowRequest && !await allowRequest(request, env, "admin-scan-verification", 30)) {
    return response({error:"Too many browser scans. Please try later."},429);
  }
  let admin=null;
  try { admin=await verifiedAdmin(request,env,fetchImpl); }
  catch{return response({error:"Admin session verification unavailable."},503);}
  if(!admin)return response({error:"Verified Admin session required."},403);
  // Free-only mode. This value must be provisioned after confirming the
  // Cloudflare Workers plan is Free. A binding alone does NOT enable scanning.
  if(env.ENABLE_FREE_BROWSER_DETECT!=="true"){
    return response({
      error:"Browser Run is not enabled. Confirm the Workers Free plan and enable free usage first.",
      code:"browser_disabled",
    },503);
  }
  if(!env.BROWSER)return response({error:"Browser Run binding is not configured.",code:"browser_unavailable"},503);
  if(allowRequest && !await allowRequest(request,env,"browser-media-detect-admin",4,admin)){
    return response({error:"Too many browser scans. Please try later."},429);
  }
  if(allowRequest && !await allowRequest(request,env,"browser-media-detect",2)){
    return response({error:"Too many browser scans. Please try later."},429);
  }
  let raw;
  try{
    raw = await readScanBody(request);
  } catch (error) {
    if (error instanceof RangeError) return response({error:"Request too large."},413);
    return response({error:"Invalid JSON body."},400);
  }
  if(raw?.authorized!==true)return response({error:"Page inspection permission required."},400);
  const target=rejectTarget(raw?.url);
  if(!target)return response({error:"A public HTTP(S) page URL is required."},400);
  if(!await claimBrowserBudget(env)){ // B3-37 validate before claiming budget
    return response({error:"Daily browser scan budget reached. Please try tomorrow.",code:"browser_daily_budget"},429);
  }
  try{
    const deadline=new AbortController();
    const deadlineTimer=setTimeout(()=>deadline.abort(),25000);
    try{
      return response(await capture(env,target.href,{signal:deadline.signal}));
    }finally{clearTimeout(deadlineTimer);}
  }catch(e){
    const message=String(e?.message||"Browser scan failed.");
    // Do not return raw exceptions, URLs or bearer tokens.
    const safe=message.includes("Browser Run")?"Browser Run is unavailable. Check the binding and Free quota."
      :"Browser could not load or inspect that page. It may block automation.";
    return response({error:safe,code:"browser_scan_failed"},422);
  }
}
