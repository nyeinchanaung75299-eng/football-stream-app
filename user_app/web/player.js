// W3-7: shared web player, external + deferred so it no longer blocks
// first paint and is immutable-cached per build stamp (W3-1). Loaded
// before any Watch tap can happen; Dart calls window.openFootballPlayer.
(() => {
    const overlay=document.getElementById('football-player-overlay');
    const inBurmese=window.ncaShellBurmese??/^my(?:-|$)/i.test(window.navigator?.language||'');
    document.documentElement.lang=inBurmese?'my':'en';
    const playerText=(english,burmese)=>inBurmese?burmese:english;
    const chooseLineTitle=playerText('Choose line','လိုင်းရွေးမယ်');
    const video=document.getElementById('football-player-video');
    const titleEl=document.getElementById('football-player-title');
    const serverButton=document.getElementById('football-player-server');
    const qualityButton=document.getElementById('football-player-quality');
    const menuPanel=document.getElementById('football-player-menu');
    const menuTitle=document.getElementById('football-player-menu-title');
    const menuBackButton=document.getElementById('football-player-menu-back');
    const menuCloseButton=document.getElementById('football-player-menu-close');
    let settingsSection='video';
    const menuItems=document.getElementById('football-player-menu-items');
    const messageEl=document.getElementById('football-player-message');
    const feedbackEl=document.getElementById('football-player-feedback');
    const recoveryEl=document.getElementById('football-player-recovery');
    const statusEl=document.getElementById('football-player-status');
    const closeButton=document.getElementById('football-player-close');
    const fitButton=document.getElementById('football-player-fit');
    const rotateButton=document.getElementById('football-player-rotate');
    const fullscreenButton=document.getElementById('football-player-fullscreen');
    const iosFullscreenButton=document.getElementById('football-player-ios-fullscreen');
    const videoWrap=document.getElementById('football-player-video-wrap');
    const videoFrame=document.getElementById('football-player-video-frame');
    const lineRail=document.getElementById('football-player-line-rail');
    const lineItems=document.getElementById('football-player-line-items');
    const customControls=document.getElementById('football-player-custom-controls');
    const playPauseButton=document.getElementById('nca-play-pause');
    const progressInput=document.getElementById('nca-player-progress');
    const timeLabel=document.getElementById('nca-player-time');
    const settingsButton=document.getElementById('nca-player-settings');
    let sources=[], shakaPlayer=null, mpegtsPlayer=null, currentTracks=[];
    let currentSourceIndex=0;
    let currentMatchId='', currentSessionId='';
    let controlsTimer=null;
    let displayMode='fit';
    let autoFallbackTried=new Set();
    const routeOverrides=new Map();
    // Backend-3: ClearKey license URL paired with a route-fallback
    // stream URL, plus a per-open cache of fetched license keys.
    const routeLicenseOverrides=new Map();
    const clearKeyLicenseCache=new Map();
    function clearKeyLicenseUrl(source,index){
      const raw=String((index!=null&&routeLicenseOverrides.get(index))||
        source?.clearkeyLicenseUrl||source?.clearkey_license_url||'').trim();
      if(!raw)return '';
      try{
        const parsed=new URL(raw);
        // V3-36: allowlist matches Dart/native protected hosts exactly;
        // no same-origin or pages.dev extras.
        const allowedHosts=new Set(['football-api.nyeinchanaung.us.ci',
          'football-api.nyeinchanaung.ccwu.cc',
          'football-public-api.nyeinchanaung75299-eng.workers.dev',
          'nca25-live-relay.vercel.app',
          'nca-network-backup-test.vercel.app']);
        if(parsed.protocol!=='https:'||parsed.username||parsed.password||
            !allowedHosts.has(parsed.hostname)||
            !/^\/p\/[^/]+\/clearkey$/.test(parsed.pathname))return '';
        return raw;
      }catch(_){return ''}
    }
    // W3-11 round 2: legacy inline pairs are scrubbed off the source
    // object the moment sources arrive (open/update) into this private
    // WeakMap, so key material never sits in player state, chooser
    // rendering, or DevTools-visible objects. It is read back only at
    // loadSource time, and only when no license URL exists. Closing
    // inline acceptance entirely still waits on the inline-only line
    // population (repository/channel lines without a license session).
    const inlineClearKeys=new WeakMap();
    function scrubInlineClearKey(source){
      if(!source||typeof source!=='object')return source;
      const keyId=String(source.keyId||source.key_id||'').trim();
      const keyData=String(source.keyData||source.key_data||'').trim();
      try{delete source.keyData;delete source.key_data;}catch(_){}
      if(/^[0-9a-f]{32}$/i.test(keyId)&&/^[0-9a-f]{32}$/i.test(keyData)){
        inlineClearKeys.set(source,{keyId:keyId.toLowerCase(),
          keyData:keyData.toLowerCase()});
        source.hasClearKey=true;
      }
      return source;
    }
    function hasClearKey(source,index){
      if(!source)return false;
      return !!(inlineClearKeys.has(source)||source.hasClearKey===true||
        source.has_clearkey===true||clearKeyLicenseUrl(source,index));
    }
    function base64UrlToHex(value){
      const alphabet='ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_';
      const clean=String(value||'').trim().replace(/=+$/,'');
      if(!clean||/[^A-Za-z0-9_-]/.test(clean))return '';
      let bits=0,accumulator=0,hex='';
      for(const char of clean){
        accumulator=(accumulator<<6)|alphabet.indexOf(char);bits+=6;
        if(bits>=8){bits-=8;hex+=((accumulator>>bits)&255).toString(16).padStart(2,'0')}
      }
      return hex;
    }
    // Stream lists no longer carry inline key_data (Backend-3). The
    // JWK is fetched lazily from the encrypted session's license URL
    // only when a ClearKey line is opened, then cached for this open
    // so line recovery does not refetch. V3-36: exactly one license
    // path is used — fetched clearKeys, or (only if fetch failed) the
    // Shaka license server — never both.
    function fetchClearKeyLicense(url){
      if(clearKeyLicenseCache.has(url))return clearKeyLicenseCache.get(url);
      const request=(async()=>{
        if(typeof fetch!=='function')return null;
        const controller=typeof AbortController!=='undefined'?new AbortController():null;
        const timer=setTimeout(()=>{try{controller?.abort()}catch(_){}},6000);
        try{
          const response=await fetch(url,{headers:{Accept:'application/json'},
            ...(controller?{signal:controller.signal}:{})});
          if(!response||!response.ok)return null;
          let data=null;
          if(response.body&&typeof response.body.getReader==='function'){
            const reader=response.body.getReader();const parts=[];let size=0;
            for(;;){
              const part=await reader.read();
              if(part.done)break;
              size+=part.value.byteLength;
              if(size>16384){try{await reader.cancel()}catch(_){}return null}
              parts.push(part.value);
            }
            const body=new Uint8Array(size);let offset=0;
            for(const part of parts){body.set(part,offset);offset+=part.byteLength}
            data=JSON.parse(new TextDecoder().decode(body));
          }else{
            data=await response.json();
          }
          // W-10: support multi-key JWKs, not just keys[0].
          const clearKeys={};
          for(const jwk of (Array.isArray(data?.keys)?data.keys:[]).slice(0,16)){
            const keyId=base64UrlToHex(jwk?.kid),keyData=base64UrlToHex(jwk?.k);
            if(keyId.length===32&&keyData.length===32)clearKeys[keyId]=keyData;
          }
          const first=Object.entries(clearKeys)[0];
          return first?{keyId:first[0],keyData:first[1],clearKeys}:null;
        }catch(_){return null}
        finally{clearTimeout(timer)}
      })();
      clearKeyLicenseCache.set(url,request);
      request.then(result=>{
        if(!result&&clearKeyLicenseCache.get(url)===request){
          clearKeyLicenseCache.delete(url);
        }
      });
      return request;
    }
    let playbackToken=0;
    let playbackStartedToken=-1;
    let playbackAttemptStartedAt=0, activeBuffering=null;
    let watchTappedAtMs=0, firstFrameReported=false, frameRequest=null;
    let startupTimer=null, stallTimer=null, fallbackTimer=null, progressTimer=null, stillTimer=null, pausedForHidden=false, menuReturnFocus=null;
    let flvReconnectTimer=null, sleepTimer=null, openGeneration=0;
    let viewerPrefs={}, startPositionSeconds=0, scoreLabel='';
    const routeStage=new Map();
    let fallbackScheduledToken=-1, awaitingPlayToken=-1;
    let playerGeneration=0, flvReconnectPending=null;
    // W-12: per-session UI state must not leak into the next open.
    function resetSessionState(){
      qualityButton.textContent='Auto';
      qualityButton.dataset.mode='auto';
      qualityButton.dataset.trackId='';
      qualityButton.dataset.manualHeight='';
      qualityButton.dataset.manualBandwidth='';
      pausedForHidden=false;
      flvReconnectPending=null;
      if(video.dataset)video.dataset.audioLanguage='';
      try{video.defaultPlaybackRate=1;video.playbackRate=1}catch(_){}
    }
    let activePlayingHandler=null;
    let playbackTeardown=Promise.resolve();
    let manualRotation=0;
    let lastPlaybackTime=NaN;
    const iosRecoveryAttempts=new Map();
    const startupTimeoutMs=20000, stallTimeoutMs=15000, engineTimeoutMs=5000;
    const scriptLoads=new Map();
    const warmedMediaRoutes=new Set();
    function connectionInfo(){
      try{return navigator.connection||{}}catch(_){return{}}
    }
    function defaultMaxHeight(){
      if(connectionInfo().saveData||viewerPrefs.dataSaver)return 480;
      if(viewerPrefs.wifiOnlyHd&&connectionInfo().type&&
          connectionInfo().type!=='wifi')return 480;
      if(dataSaver())return 720;
      const width=window.innerWidth||0;
      if(width&&width<=900)return 720;
      if(connectionInfo().effectiveType&&
          connectionInfo().effectiveType!=='4g')return 720;
      return 1080;
    }
    function dataSaver(){
      const c=connectionInfo();
      return viewerPrefs.dataSaver===true||c.saveData===true||
        ['slow-2g','2g','3g'].includes(c.effectiveType);
    }
    let bufferingEventCount=0, bufferingTotalMs=0;
    const viewerPlaybackTabs=new Set(['live','live2','soco','yyzb','cola','fawa','channels','hl','combat']);

    function playbackClock(){
      return window.performance&&typeof window.performance.now==='function'
        ? window.performance.now() : Date.now();
    }

    function playbackProperties(index=currentSourceIndex){
      const source=sources[index]||{};
      const rawId=String(source.id||source.lineId||source.linkId||'');
      // W-19: route kind only, never the hostname.
      let route='';
      try{
        const host=new URL(String(routeOverrides.get(index)||source.url||'')).hostname;
        route=host==='nca25-live-relay.vercel.app'?'vercel'
          :/(?:us\.ci|ccwu\.cc)$/.test(host)?'cloudflare':'direct';
      }catch(_){}
      return {
        selected_index:index,
        line_count:sources.length,
        stream_type:sourceType(source),
        ...(viewerPlaybackTabs.has(source.viewerTab)?{viewer_tab:source.viewerTab}:{}),
        ...(/^[A-Za-z0-9_:-]{1,128}$/.test(rawId)?{line_id:rawId}:{}),
        ...(route?{route}:{}),
      };
    }

    function capturePlayerEvent(name,properties={}){
      try{
        if(window.ncaAnalyticsOptedOut)return;
        if(window.posthog && typeof window.posthog.capture==='function'){
          window.posthog.capture(name,{
            app:'nca_viewer',
            platform:'web',
            ...(currentMatchId?{match_id:currentMatchId}:{}),
            ...playbackProperties(),
            ...properties
          });
        }
      }catch(_){}
    }

    function beginBuffering(index,token){
      if(!isCurrentPlayback(token)||document.hidden||activeBuffering?.token===token)return;
      activeBuffering={token,startedAt:playbackClock(),
        phase:playbackStartedToken===token?'rebuffer':'startup'};
      statusEl.textContent=activeBuffering.phase==='startup'
        ?playerText('Opening stream…','ဗီဒီယို ဖွင့်နေပါတယ်…')
        :playerText('Buffering…','ဗီဒီယို ခဏစောင့်ပါ…');
      if(stillTimer)clearTimeout(stillTimer);
      stillTimer=setTimeout(()=>{
        if(activeBuffering?.token===token && isCurrentPlayback(token) && feedbackEl.hidden){
          statusEl.textContent=playerText('Still connecting…',
            'ဆက်လက် ချိတ်ဆက်နေဆဲ…');
          revealControls();
          showMessage(playerText('Still connecting. You can wait, retry, or change line.',
            'ဆက်လက် ချိတ်ဆက်နေဆဲ။ စောင့်ပါ၊ ပြန်စမ်းပါ သို့မဟုတ် လိုင်းပြောင်းပါ။'),true);
        }
      },5000);
      bufferingEventCount++;
      if(bufferingEventCount===1)capturePlayerEvent('playback buffering',{
        ...playbackProperties(index),phase:activeBuffering.phase
      });
    }

    function finishBuffering(index,token){
      if(!isCurrentPlayback(token)||activeBuffering?.token!==token)return;
      const buffering=activeBuffering;
      activeBuffering=null;
      if(stillTimer){clearTimeout(stillTimer);stillTimer=null}
      statusEl.textContent='';
      bufferingTotalMs+=Math.max(0,Math.round(playbackClock()-buffering.startedAt));
    }

    // W3-8: CDN engine copies are pinned by SRI to the same bytes CI
    // vendors locally (checksums in deploy-web.yml).
    const engineIntegrity={
      shaka:'sha256-si39umMRBMSKZUy2I7CLD3ni1SyDwOm0t8/1RzC1WJQ=',
      mpegts:'sha256-vaMXSHNqacthDC7fRiPmM/H09Htb2oNmjI0oflGww6g='
    };
    function loadScriptOnce(src,key){
      if(window[key]) return Promise.resolve();
      if(scriptLoads.has(src)) return scriptLoads.get(src);
      const promise=new Promise((resolve,reject)=>{
        const script=document.createElement('script');
        let settled=false;
        const finish=error=>{
          if(settled)return;
          settled=true;
          clearTimeout(timer);
          script.onload=null;script.onerror=null;
          if(error){script.remove();reject(error)}else resolve();
        };
        const timer=setTimeout(()=>finish(new Error(key+' player engine timed out.')),engineTimeoutMs);
        script.src=src;
        script.async=true;
        let sameOrigin=false;
        try{sameOrigin=src.startsWith(location.origin);}catch(_){}
        if(/^https:\/\//.test(src)&&engineIntegrity[key]&&!sameOrigin){
          script.integrity=engineIntegrity[key];
          script.crossOrigin='anonymous';
        }
        script.onload=()=>finish(window[key]?null:new Error(key+' player engine loaded without a global.'));
        script.onerror=()=>finish(new Error('Could not load '+key+' player engine.'));
        document.head.appendChild(script);
      }).catch(error=>{
        // Failed or hung downloads must not poison a later manual retry.
        scriptLoads.delete(src);
        throw error;
      });
      scriptLoads.set(src,promise);
      return promise;
    }

    async function loadScriptFallback(urls,key){
      if(window[key])return;
      if(!urls.length)throw new Error('Could not load '+key+' player engine.');
      // W-06/W3-8: stagger-race local vs CDN instead of sequential
      // 5s-per-source waits, but on slow/unknown links give the local copy
      // a long head start so Myanmar mobile does not download the engine
      // twice. Only the first settled winner is honoured; a late script
      // is the identical pinned version, so its global is equivalent.
      let winner=false, failures=0, lastError=null;
      await new Promise((resolve,reject)=>{
        const attempt=(src,delay)=>{
          const start=()=>{
            if(winner)return;
            loadScriptOnce(src,key).then(()=>{
              if(winner)return;
              winner=true;resolve();
            }).catch(error=>{
              lastError=error;failures++;
              if(failures>=urls.length&&!winner)reject(lastError);
            });
          };
          if(delay>0)setTimeout(start,delay);else start();
        };
        const raceDelay=dataSaver()?6000
          :connectionInfo().effectiveType==='4g'?1200:3000;
        urls.forEach((src,i)=>attempt(src,i===0?0:raceDelay*i));
      });
      if(!window[key])throw lastError||new Error('Could not load '+key+' player engine.');
    }

    function sameOriginAsset(path){
      try{
        if(location.protocol==='http:'||location.protocol==='https:'){
          return new URL(path,document.baseURI).toString();
        }
      }catch(_){}
      return '';
    }

    async function ensurePlayerEngine(type,url){
      if(type==='flv'){
        const local=sameOriginAsset('vendor/mpegts.js?v=1.8.2');
        await loadScriptFallback([
          ...(local?[local]:[]),
          'https://cdn.jsdelivr.net/npm/mpegts.js@1.8.2/dist/mpegts.js'
        ],'mpegts');
        return;
      }
      if(type==='hls'||type==='dash'){
        if(type==='hls' && isIOS() &&
            video.canPlayType('application/vnd.apple.mpegurl')) return;
        // iOS needs the 5.2 ClearKey WebCrypto path; bypass older cached bundles.
        const local=sameOriginAsset('vendor/shaka-player.compiled.js?v=5.2.12');
        await loadScriptFallback([
          ...(local?[local]:[]),
          'https://ajax.googleapis.com/ajax/libs/shaka-player/5.2.12/shaka-player.compiled.js',
          'https://cdn.jsdelivr.net/npm/shaka-player@5.2.12/dist/shaka-player.compiled.js'
        ],'shaka');
      }
    }

    let controlsReturnFocus=null;
    function hideControls(){
      if(!menuPanel.classList.contains('hidden'))return;
      if(document.activeElement&&overlay.contains?.(document.activeElement)&&
          document.activeElement!==document.body){
        controlsReturnFocus=document.activeElement;
        try{document.activeElement.blur?.()}catch(_){}
      }
      const bar=document.getElementById('football-player-topbar');
      bar.classList.add('controls-hidden');
      lineRail.classList.add('controls-hidden');
      customControls.classList.add('controls-hidden');
      // Viewer-30: hidden controls must not stay keyboard-focusable.
      for(const el of [bar,lineRail,customControls]){
        try{el.inert=true}catch(_){}
        el.setAttribute('aria-hidden','true');
      }
    }

    function revealControls(){
      const bar=document.getElementById('football-player-topbar');
      bar.classList.remove('controls-hidden');
      lineRail.classList.remove('controls-hidden');
      customControls.classList.remove('controls-hidden');
      for(const el of [bar,lineRail,customControls]){
        try{el.inert=false}catch(_){}
        el.removeAttribute('aria-hidden');
      }
      if(controlsTimer)clearTimeout(controlsTimer);
      controlsTimer=setTimeout(hideControls,7000);
      if(controlsReturnFocus&&document.contains?.(controlsReturnFocus)){
        const target=controlsReturnFocus;controlsReturnFocus=null;
        try{target.focus()}catch(_){}
      }
    }

    function showMessage(text,canRecover=false){
      if(text)statusEl.textContent='';
      messageEl.textContent=text||'';
      feedbackEl.hidden=!text;
      recoveryEl.hidden=!canRecover;
    }

    function layoutIOSVideoFrame(){
      if(!overlay.classList.contains('ios-native-mode') || video.webkitDisplayingFullscreen)return;
      const width=videoWrap.clientWidth,height=videoWrap.clientHeight;
      if(!width || height<=0)return;
      const ratio=video.videoWidth>0 && video.videoHeight>0
        ? video.videoWidth/video.videoHeight : 16/9;
      const pictureWidth=Math.min(width,height*ratio);
      videoFrame.style.width=pictureWidth+'px';
      videoFrame.style.height=(pictureWidth/ratio)+'px';
    }

    function layoutVideoFrame(){
      if(overlay.classList.contains('ios-native-mode')){
        layoutIOSVideoFrame();
        return;
      }
      // Source aspect ratio is preserved in Fit; the portrait VIDEO BOX is
      // sized by CSS, never by a wide cropped aspect-ratio preset.
      videoFrame.style.width='100%';
      videoFrame.style.height='100%';
    }

    function syncIOSSystemRotationControls(){
      const systemRotationOnly=isIOS();
      const topbar=document.getElementById('football-player-topbar');

      if(systemRotationOnly){
        // Keep Apple's native player/fullscreen/system rotation, and retain
        // only Back + Line + Quality as a compact strip outside the video.
        clearManualRotation();
        closePlayerMenu();
        overlay.classList.add('ios-native-mode');
        topbar?.classList.remove('controls-hidden');

        video.controls=true;
        video.classList.remove('nca-custom-fullscreen');
        video.removeAttribute('controlslist');
        video.removeAttribute('disablepictureinpicture');
        video.removeAttribute('disableremoteplayback');
        video.setAttribute('x-webkit-airplay','allow');
      }else{
        overlay.classList.remove('ios-native-mode');
        videoFrame.style.width='';
        videoFrame.style.height='';
        if(topbar)topbar.style.display='';
        video.classList.add('nca-custom-fullscreen');
        video.setAttribute('controlslist','nodownload nofullscreen');
        video.removeAttribute('disablepictureinpicture');
        video.removeAttribute('x-webkit-airplay');
      }
    }

    function isCurrentPlayback(token){
      return token===playbackToken && overlay.classList.contains('open');
    }

    function clearPlaybackWatchdogs(){
      if(startupTimer!==null)clearTimeout(startupTimer);
      if(stallTimer!==null)clearTimeout(stallTimer);
      startupTimer=null;stallTimer=null;
    }

    function clearProgressWatchdog(){
      if(progressTimer!==null)clearTimeout(progressTimer);
      progressTimer=null;
    }

    function cancelPlaybackTimers(){
      clearPlaybackWatchdogs();
      clearProgressWatchdog();
      if(fallbackTimer!==null)clearTimeout(fallbackTimer);
      fallbackTimer=null;fallbackScheduledToken=-1;
      if(flvReconnectTimer!==null)clearTimeout(flvReconnectTimer);
      flvReconnectTimer=null;
    }

    function armStartupWatchdog(index,token){
      if(startupTimer!==null)clearTimeout(startupTimer);
      const timeoutMs=hasPendingRoute(index)?8000:isIOS()
        ? (sourceType(sources[index]||{})==='dash'?30000:12000)
        : startupTimeoutMs;
      startupTimer=setTimeout(()=>{
        startupTimer=null;
        if(isCurrentPlayback(token) && awaitingPlayToken!==token){
          fallbackToNextLine(index,'This line did not start in time',token,'startup_timeout');
        }
      },timeoutMs);
    }

    function isIOSRecoverableSource(index){
      const source=sources[index]||{};
      const type=sourceType(source);
      const url=String(source.url||'').toLowerCase();
      return isIOS() && (
        type==='hls' ||
        type==='m3u8' ||
        type==='dash' ||
        type==='mpd' ||
        type==='flv' ||
        url.includes('.m3u8') ||
        url.includes('.mpd')
      );
    }

    function retryIOSSource(index,token){
      if(!isCurrentPlayback(token) || !isIOSRecoverableSource(index))return false;
      if(fallbackScheduledToken===token)return true;
      const attempts=iosRecoveryAttempts.get(index)||0;
      if(attempts>=1)return false;
      iosRecoveryAttempts.set(index,attempts+1);
      fallbackScheduledToken=token;
      clearPlaybackWatchdogs();
      clearProgressWatchdog();
      showMessage('Stream paused • reconnecting…');
      fallbackTimer=setTimeout(()=>{
        fallbackTimer=null;
        if(isCurrentPlayback(token))loadSource(index,false);
      },350);
      return true;
    }

    function armProgressWatchdog(index,token){
      const initialTime=Number(video.currentTime);
      if(!Number.isFinite(initialTime) || !Number.isFinite(Number(video.readyState))){
        return;
      }
      clearProgressWatchdog();
      let lastTime=initialTime;
      let stuckTicks=0;

      const check=()=>{
        progressTimer=null;
        if(!isCurrentPlayback(token) || video.paused || video.ended)return;

        const now=Number(video.currentTime)||0;
        if(video.seeking || document.hidden){
          stuckTicks=0;
          lastTime=now;
        }else if(now>lastTime+0.05){
          stuckTicks=0;
          lastTime=now;
        }else{
          stuckTicks+=1;
        }

        // An empty buffer must also count as a freeze. Allow segment retries
        // time to finish instead of tearing down iOS playback after 5–8s.
        if(stuckTicks>=8){
          beginBuffering(index,token);
          if(retryIOSSource(index,token))return;
          fallbackToNextLine(
            index,
            'This line stopped advancing',
            token,
            'stall_timeout'
          );
          return;
        }
        progressTimer=setTimeout(check,2000);
      };
      progressTimer=setTimeout(check,2500);
    }

    function armStallWatchdog(){
      const token=playbackToken, index=currentSourceIndex;
      if(!isCurrentPlayback(token) || playbackStartedToken!==token ||
          awaitingPlayToken===token || stallTimer!==null || video.paused)return;
      const stalledAt=Number(video.currentTime);
      stallTimer=setTimeout(()=>{
        stallTimer=null;
        if(isCurrentPlayback(token) && !video.paused){
          if(document.hidden || video.seeking ||
              Number(video.currentTime)>stalledAt+0.05)return;
          if(retryIOSSource(index,token))return;
          fallbackToNextLine(index,'This line stopped responding',token,'stall_timeout');
        }
      },stallTimeoutMs);
    }

    function safeErrorDetails(error){
      const details={};
      for(const [key,value] of [
        ['error_code',error&&error.code],
        ['error_category',error&&error.category]
      ]){
        if(typeof value==='number' && Number.isInteger(value) && value>=0 && value<1000000){
          details[key]=value;
        }
      }
      return details;
    }

    function playbackFailure(error,index,token){
      const drmError=error && error.category===6;
      return fallbackToNextLine(
        index,
        drmError?'This line needs a compatible DRM player':'This line could not be played in this browser',
        token,
        drmError?'drm_error':'playback_error',
        safeErrorDetails(error)
      );
    }

    function showPlayPrompt(index,token){
      clearPlaybackWatchdogs();
      awaitingPlayToken=token;
      showMessage('Tap Play to start this line. ');
      const button=document.createElement('button');
      button.type='button';button.className='football-control';
      button.textContent='Play';
      button.addEventListener('click',()=>{
        if(!isCurrentPlayback(token) || fallbackScheduledToken===token)return;
        awaitingPlayToken=-1;
        playbackAttemptStartedAt=playbackClock();
        beginBuffering(index,token);
        armStartupWatchdog(index,token);
        requestVideoPlay(index,token);
      });
      messageEl.appendChild(button);
      revealControls();
    }

    async function requestVideoPlay(index,token){
      try{
        // Call play before awaiting so an explicit tap retains user activation.
        await video.play();
        if(!isCurrentPlayback(token) || fallbackScheduledToken===token)return;
        showMessage('');
      }catch(error){
        if(!isCurrentPlayback(token) || fallbackScheduledToken===token)return;
        if(error && error.name==='NotAllowedError'){
          showPlayPrompt(index,token);
          capturePlayerEvent('playback needs user interaction',{
            selected_index:index,
            stream_type:sourceType(sources[index]||{})
          });
          return;
        }
        // A source change can abort play without indicating a broken stream.
        if(error && error.name==='AbortError')return;
        await playbackFailure(error,index,token);
      }
    }

    function isIOS(){
      return /iPad|iPhone|iPod/.test(navigator.userAgent) ||
        (navigator.platform==='MacIntel' && navigator.maxTouchPoints>1);
    }

    function hasWebKitStreamingEngine(){
      return !!(window.ManagedMediaSource || window.MediaSource);
    }

    function sourceSupport(source){
      const type=sourceType(source);
      const keyed=hasClearKey(source);
      // W-12: browsers cannot set Referer/Origin/User-Agent/Cookie
      // headers, and plain-HTTP media is mixed content on an HTTPS page.
      const requiredHeaders=source.headers||source.requiredHeaders||{};
      const headerNames=Array.isArray(requiredHeaders)
        ? requiredHeaders.map(h=>String(h?.name||h).toLowerCase())
        : Object.keys(requiredHeaders).map(h=>h.toLowerCase());
      if(headerNames.some(h=>['referer','origin','user-agent','cookie'].includes(h))){
        return {ok:false,reason:'Needs custom headers • use the Android app for this line'};
      }
      try{
        const parsed=new URL(String(source.url||''));
        if(!['http:','https:'].includes(parsed.protocol)){
          return {ok:false,reason:'Unsupported stream address for web'};
        }
        if(parsed.protocol==='http:'&&location.protocol==='https:'){
          return {ok:false,reason:'HTTP stream blocked on secure web • use the Android app'};
        }
      }catch(_){
        if(source.url)return {ok:false,reason:'Invalid stream address'};
      }

      if(isIOS() && type==='dash'){
        if(!hasWebKitStreamingEngine()){
          return {
            ok:false,
            reason:'DASH needs modern iOS WebKit (iOS 17.1+) or an HLS/FLV backup'
          };
        }
        if(keyed && !(window.crypto&&window.crypto.subtle)){
          return {
            ok:false,
            reason:'ClearKey needs HTTPS and WebCrypto in this browser'
          };
        }
        return {
          ok:true,
          reason:keyed
            ? 'DASH • ClearKey via WebCrypto'
            : 'DASH • browser compatibility will be checked by the player'
        };
      }

      if(isIOS() && type==='flv'){
        if(!hasWebKitStreamingEngine()){
          return {
            ok:false,
            reason:'FLV needs iOS 17.1+ ManagedMediaSource'
          };
        }
        return {
          ok:true,
          reason:'FLV • iPhone Web compatible'
        };
      }

      if(type==='flv' && window.mpegts && typeof mpegts.isSupported==='function'){
        if(!mpegts.isSupported()){
          return {ok:true, reason:'Browser support may be limited'};
        }
      }

      return {ok:true, reason:''};
    }

    function hasPendingRoute(index){
      const stage=routeStage.get(index)||0;
      const field=stage===0?'routeFallbackUrl':stage===1?'routeFallback2Url':null;
      return !!field&&!!String(sources[index]?.[field]||'').trim();
    }

    async function fallbackToNextLine(failedIndex,message,token,reason='line_unavailable',details={}){
      if(!isCurrentPlayback(token) || fallbackScheduledToken===token)return;
      fallbackScheduledToken=token;
      clearPlaybackWatchdogs();
      try{video.pause()}catch(_){}
      // DRM errors still get the route fallback: the paired relay license
      // URL is exactly the recovery when the Cloudflare license host is
      // blocked. Only unsupported-browser skips it.
      if(hasPendingRoute(failedIndex) && reason!=='unsupported_browser'){
        const stage=routeStage.get(failedIndex)||0;
        routeStage.set(failedIndex,stage+1);
        const fallback=String(sources[failedIndex][
          stage===0?'routeFallbackUrl':'routeFallback2Url']);
        routeOverrides.set(failedIndex,fallback);
        const fallbackLicense=String(sources[failedIndex][
          stage===0?'routeFallbackLicenseUrl':'routeFallback2LicenseUrl']||'').trim();
        if(fallbackLicense)routeLicenseOverrides.set(failedIndex,fallbackLicense);
        else routeLicenseOverrides.delete(failedIndex);
        const route=fallback.startsWith('https://nca25-live-relay.vercel.app/')?'vercel':'cloudflare';
        capturePlayerEvent('playback route fallback',{route,selected_index:failedIndex});
        // loadSource invalidates old events synchronously before awaiting teardown.
        await loadSource(failedIndex,false);
        return;
      }
      autoFallbackTried.add(failedIndex);
      const failed=sources[failedIndex]||{};
      capturePlayerEvent('playback line failed',{
        selected_index:failedIndex,
        line_count:sources.length,
        stream_type:sourceType(failed),
        reason,
        ...details
      });

      const triedIds=new Set([...autoFallbackTried]
        .map(i=>String(sources[i]?.id||'').replace(/-(vpn-free|cloudflare-alt)$/,''))
        .filter(Boolean));
      let candidates=[...sources.keys()]
        .filter(i=>!autoFallbackTried.has(i))
        .filter(i=>sourceSupport(sources[i]).ok)
        // W-09: skip transport duplicates of already-tried lines.
        .filter(i=>{
          const id=String(sources[i]?.id||'').replace(/-(vpn-free|cloudflare-alt)$/,'');
          return !['vercel-fallback','cloudflare-fallback'].includes(sources[i]?.transport)||
            !triedIds.has(id);
        });
      // W-09: Cloudflare/direct before Vercel transport duplicates.
      const transportRank=i=>sources[i]?.transport==='vercel-fallback'?2
        :sources[i]?.transport==='cloudflare-fallback'?1:0;
      candidates.sort((a,b)=>transportRank(a)-transportRank(b));
      if(isIOS()){
        const rank=(i)=>{
          const source=sources[i]||{};
          const type=sourceType(source);
          const hasKey=hasClearKey(source);
          if(type==='hls')return 0;
          if(type==='flv')return 1;
          if(type==='mp4')return 2;
          if(type==='dash'&&!hasKey)return 3;
          if(type==='auto')return 4;
          return 9;
        };
        candidates.sort((a,b)=>rank(a)-rank(b));
      }

      if(candidates.length){
        const nextIndex=candidates[0];
        capturePlayerEvent('playback auto fallback',{
          from_index:failedIndex,
          to_index:nextIndex,
          line_count:sources.length
        });
        showMessage(playerText(
          'Line '+(failedIndex+1)+' failed, trying Line '+(nextIndex+1)+'…',
          'လိုင်း '+(failedIndex+1)+' မရပါ၊ လိုင်း '+(nextIndex+1)+' စမ်းနေသည်…'));
        fallbackTimer=setTimeout(()=>{
          fallbackTimer=null;
          if(isCurrentPlayback(token) && fallbackScheduledToken===token){
            loadSource(nextIndex,false);
          }
        },450);
        return;
      }

      // W-2: terminal state destroys the playback engine, or a live
      // manifest/segment/FLV download keeps burning bandwidth (Vercel
      // relay included) behind the error screen. Retry/choose-line
      // start a fresh loadSource.
      await destroyPlayback();
      if(!isCurrentPlayback(token))return;
      // A timeout can also be a proxy/origin or manifest problem. Do not
      // diagnose the failure as 'HLS required' from the source format alone.
      messageEl.setAttribute('role','alert');
      showMessage(playerText((message||'No working line')+
        ' • No other working line is available.','ဗီဒီယို ဖွင့်မရပါ။ လိုင်းပြောင်းပါ သို့မဟုတ် ပြန်စမ်းပါ။'),true);
      revealControls();
      if(controlsTimer){clearTimeout(controlsTimer);controlsTimer=null}
    }

    function closePlayerMenu(){
      setMenuExpanded(false);
      menuPanel.classList.remove('settings-open');
      menuPanel.classList.add('hidden');
      menuItems.innerHTML='';
      if(overlay.classList.contains('open'))revealControls();
      // Viewer-30: restore focus to the control that opened the menu.
      if(menuReturnFocus && document.contains?.(menuReturnFocus)){
        try{menuReturnFocus.focus()}catch(_){}
      }
      menuReturnFocus=null;
    }
    for(const button of [serverButton,qualityButton,settingsButton]){
      button.setAttribute?.('aria-haspopup','dialog');
      button.setAttribute?.('aria-expanded','false');
    }
    function setMenuExpanded(open){
      for(const button of [serverButton,qualityButton,settingsButton])
        button.setAttribute?.('aria-expanded',String(open));
    }
    function openMenuPanel(){
      setMenuExpanded(true);
      menuReturnFocus=document.activeElement;
      menuPanel.classList.remove('hidden');
      const first=menuItems.querySelector?.('button:not([disabled])');
      if(first)try{first.focus()}catch(_){}
    }

    function safeLineLabel(source,index){
      const fallback='Server '+(index+1);
      const original=String(source&&source.label||'').trim();
      const match=original.match(/^[^•·\n]{1,90}\s+(?:vs\.?|v)\s+[^•·\n]{1,90}\s*[•·]\s*(.+)$/i);
      const raw=(match&&match[1].trim())||original;
      if(!raw || raw.length>72)return fallback;
      // Labels are presentation-only. Never let a URL, hostname, header or
      // credential-shaped value become visible in the compact player UI.
      if(/[\/:?=&@\\]/.test(raw) ||
          /(?:^|\s)(?:[a-z0-9-]+\.)+[a-z]{2,}(?:\s|$)/i.test(raw) ||
          /\b(?:referer|origin|authorization|token|key|kid)\s*[:=]/i.test(raw) ||
          /\b[0-9a-f]{24,}\b/i.test(raw))return fallback;
      // Remove only repeated provider words in the visible label.
      return raw.replace(/^\s*([^·•|]+?)\s*[·•|]\s*\1(?=\s*[·•|]|$)/i,'$1').trim();
    }

    function safeLineResolution(source){
      const raw=String(source&&source.resolution||'').trim();
      return /^(?:\d{3,4}p|auto|sd|hd|fhd|uhd|4k)$/i.test(raw)?raw:'';
    }

    function visibleLineEntries(){
      return sources.flatMap((source,index)=>
        ['vercel-fallback','cloudflare-fallback'].includes(source.transport)?[]:[{source,index}]);
    }
    function displayLineIndex(){
      const current=sources[currentSourceIndex]||{};
      if(!['vercel-fallback','cloudflare-fallback'].includes(current.transport))return currentSourceIndex;
      const originalId=String(current.id||'').replace(/-(vpn-free|cloudflare-alt)$/,'');
      const primary=sources.findIndex(v=>!['vercel-fallback','cloudflare-fallback'].includes(v.transport)&&String(v.id||'')===originalId);
      return primary>=0?primary:currentSourceIndex;
    }
    function renderLineRail(){
      lineItems.innerHTML='';
      const visible=visibleLineEntries();
      const singleChannel=visible.length<=1;
      lineRail.classList.toggle('hidden',singleChannel);
      serverButton.style.display=singleChannel?'none':'';
      if(singleChannel)return;
      const index=displayLineIndex(), source=sources[index]||{};
      const label=safeLineLabel(source,index), type=sourceType(source).toUpperCase();
      const item=document.createElement('button');
      item.type='button';
      item.className='football-line-chip current';
      item.setAttribute('aria-label','Current line '+label+'. Change line');
      item.innerHTML='<span class="football-line-chip-copy">'+
        '<span class="football-line-chip-label">✓ '+escapeHtml(label)+'</span>'+
        '<span class="football-line-chip-meta">'+escapeHtml([safeLineResolution(source),type].filter(Boolean).join(' · '))+' · ▾ Change line</span></span>';
      item.addEventListener('click',openLineMenu);
      lineItems.appendChild(item);
    }

    function openLineMenu(){
      revealControls();
      menuTitle.textContent=chooseLineTitle;
      menuItems.innerHTML='';
      visibleLineEntries().forEach(({source,index})=>{
        const type=sourceType(source).toUpperCase();
        const support=sourceSupport(source);
        const item=document.createElement('button');
        item.type='button';
        item.className='football-menu-item'+
          (index===displayLineIndex()?' current':'');
        item.disabled=false;
        const label=safeLineLabel(source,index);
        item.innerHTML=
          '<span class="football-menu-item-main">'+
          '<span class="football-menu-item-label">'+escapeHtml(label)+'</span>'+
          '<span class="football-menu-item-sub">'+escapeHtml(
            [safeLineResolution(source),support.reason || (type==='AUTO'?'Auto / Direct':type)].filter(Boolean).join(' · ')
          )+'</span>'+
          '</span>'+
          (index===displayLineIndex()?'<span class="football-menu-item-badge">PLAYING</span>':
            autoFallbackTried.has(index)?'<span class="football-menu-item-badge">'+
              escapeHtml(playerText('Failed','မအောင်မြင်'))+'</span>':'');
        item.addEventListener('click',()=>{
          closePlayerMenu();
          capturePlayerEvent('playback line selected',{
            selected_index:index,
            line_count:sources.length,
            stream_type:sourceType(source)
          });
          loadSource(index,true);
        });
        menuItems.appendChild(item);
      });
      openMenuPanel();
    }

    // W2-25: one quality-choice model renders both the quality menu
    // and the settings VIDEO section, so they cannot drift apart.
    function qualityChoices(){
      const choices=[{
        label:'Auto', sub:'Adaptive quality',
        selected:qualityButton.dataset.mode!=='manual',
        apply(){
          if(shakaPlayer)shakaPlayer.configure({abr:{enabled:true,restrictions:{maxHeight:defaultMaxHeight()}}});
          qualityButton.textContent='Auto';
          qualityButton.dataset.mode='auto';
          qualityButton.dataset.trackId='';
          qualityButton.dataset.manualHeight='';
          qualityButton.dataset.manualBandwidth='';
          capturePlayerEvent('playback quality selected',{quality:'auto'});
        },
      }];
      for(const track of currentTracks){
        const bitrate=Number(track.bandwidth)||0;
        const label=(track.width&&track.height?track.width+' × '+track.height:
          (track.height||'?')+'p')+(bitrate?' · '+(bitrate/1000000).toFixed(2)+' Mbps':'');
        choices.push({
          label, sub:'Manual quality',
          selected:qualityButton.dataset.trackId===String(track.id),
          apply(){
            if(shakaPlayer){
              shakaPlayer.configure({abr:{enabled:false,restrictions:{maxHeight:10000}}});
              shakaPlayer.selectVariantTrack(track,true);
            }
            qualityButton.textContent=(track.height||'Auto')+'p';
            qualityButton.dataset.mode='manual';
            qualityButton.dataset.trackId=String(track.id);
            qualityButton.dataset.manualHeight=String(track.height||'');
            qualityButton.dataset.manualBandwidth=String(track.bandwidth||'');
            capturePlayerEvent('playback quality selected',{quality:label});
          },
        });
      }
      return choices;
    }
    function openQualityMenu(){
      revealControls();
      menuTitle.textContent='Video quality';
      menuItems.innerHTML='';
      for(const choice of qualityChoices()){
        const item=document.createElement('button');
        item.type='button';
        item.className='football-menu-item'+(choice.selected?' current':'');
        item.innerHTML='<span class="football-menu-item-main"><span class="football-menu-item-label">'+escapeHtml(choice.label)+'</span><span class="football-menu-item-sub">'+escapeHtml(choice.sub)+'</span></span>';
        item.addEventListener('click',()=>{choice.apply();closePlayerMenu();});
        menuItems.appendChild(item);
      }
      if(currentTracks.length===0){
        const info=document.createElement('div');
        info.className='football-menu-item unsupported';
        info.innerHTML='<span class="football-menu-item-main"><span class="football-menu-item-label">Auto only</span><span class="football-menu-item-sub">This browser/source does not expose manual qualities.</span></span>';
        menuItems.appendChild(info);
      }
      openMenuPanel();
    }

    function formatPlaybackTime(seconds){
      const n=Math.max(0,Math.floor(Number(seconds)||0));
      return n>=3600?Math.floor(n/3600)+':'+String(Math.floor(n/60)%60).padStart(2,'0')+':'+String(n%60).padStart(2,'0'):
        Math.floor(n/60)+':'+String(n%60).padStart(2,'0');
    }
    const skipBackButton=document.getElementById('nca-skip-back');
    const skipNextButton=document.getElementById('nca-skip-next');
    const backLiveButton=document.getElementById('nca-back-live');
    const pipButton=document.getElementById('nca-pip');
    backLiveButton.textContent=playerText('Back to live','Live သို့');
    function seekRange(){
      try{
        const ranges=video.seekable;
        if(ranges&&ranges.length){
          const start=ranges.start(ranges.length-1),end=ranges.end(ranges.length-1);
          if(Number.isFinite(start)&&Number.isFinite(end)&&end>start)return{start,end};
        }
      }catch(_){}
      const d=Number(video.duration);
      return Number.isFinite(d)&&d>0?{start:0,end:d}:null;
    }
    backLiveButton.addEventListener('click',()=>{
      const range=seekRange();
      // Live edge minus a safety offset; seeking to the very edge stalls.
      if(range){try{video.currentTime=Math.max(range.start,range.end-4)}catch(_){}}
      Promise.resolve(video.play()).catch(()=>{});
      updatePlaybackControls();revealControls();
    });
    const webkitPiP=typeof video.webkitSetPresentationMode==='function'&&
      typeof video.webkitSupportsPresentationMode==='function'&&
      video.webkitSupportsPresentationMode('picture-in-picture');
    if(!document.pictureInPictureEnabled && !webkitPiP)pipButton.hidden=true;
    pipButton.setAttribute('aria-pressed','false');
    // W2-27: PiP can start/stop outside our button (browser UI, close);
    // keep aria-pressed honest from the platform events.
    const syncPiPAria=()=>pipButton.setAttribute('aria-pressed',String(
      Boolean(document.pictureInPictureElement)||
      video.webkitPresentationMode==='picture-in-picture'));
    video.addEventListener('enterpictureinpicture',syncPiPAria);
    video.addEventListener('leavepictureinpicture',syncPiPAria);
    video.addEventListener('webkitpresentationmodechanged',syncPiPAria);
    pipButton.addEventListener('click',async()=>{
      try{
        if(document.pictureInPictureElement)await document.exitPictureInPicture();
        else if(video.webkitPresentationMode==='picture-in-picture')
          video.webkitSetPresentationMode('inline');
        else if(video.requestPictureInPicture)await video.requestPictureInPicture();
        else if(webkitPiP)video.webkitSetPresentationMode('picture-in-picture');
        pipButton.setAttribute('aria-pressed',String(
          Boolean(document.pictureInPictureElement)||
          video.webkitPresentationMode==='picture-in-picture'));
      }catch(_){
        showMessage(playerText('Picture in picture is not available for this line.',
          'ဒီလိုင်းအတွက် PiP မရပါ။'),true);
      }
      revealControls();
    });
    function updatePlaybackControls(){
      const range=seekRange(),at=Number(video.currentTime)||0,finite=Boolean(range);
      const span=finite?range.end-range.start:0;
      const behind=finite?Math.max(0,range.end-at):0;
      timeLabel.textContent=finite?formatPlaybackTime(at-range.start)+' / '+formatPlaybackTime(span)+
        (behind>30?' · -'+formatPlaybackTime(behind):''):'● LIVE';
      progressInput.disabled=!finite;
      if(document.activeElement!==progressInput)
        progressInput.value=finite?String(Math.min(1000,Math.max(0,Math.round((at-range.start)/span*1000)))):'0';
      // Viewer-25: skip disabled on non-seekable live, not fake-enabled.
      skipBackButton.disabled=!finite;
      skipNextButton.disabled=!finite;
      backLiveButton.hidden=!(finite&&behind>30);
      playPauseButton.textContent=video.paused?'▶':'Ⅱ';
      playPauseButton.setAttribute('aria-label',video.paused?'Play':'Pause');
    }
    document.getElementById('nca-skip-back').addEventListener('click',()=>{
      const range=seekRange();
      try{video.currentTime=Math.max(range?range.start:0,(Number(video.currentTime)||0)-5)}catch(_){}
      updatePlaybackControls();revealControls();
    });
    document.getElementById('nca-skip-next').addEventListener('click',()=>{
      const at=Number(video.currentTime)||0,range=seekRange();
      try{video.currentTime=range?Math.min(range.end-2,at+15):at+15}catch(_){}
      updatePlaybackControls();revealControls();
    });
    playPauseButton.addEventListener('click',()=>{
      if(video.paused)Promise.resolve(video.play()).catch(()=>{});else video.pause();
      updatePlaybackControls();revealControls();
    });
    progressInput.addEventListener('input',()=>{
      const range=seekRange();
      if(range){
        const target=range.start+(range.end-range.start)*Number(progressInput.value)/1000;
        timeLabel.textContent=formatPlaybackTime(target-range.start)+' / '+formatPlaybackTime(range.end-range.start);
        progressInput.setAttribute('aria-valuetext',formatPlaybackTime(target-range.start));
      }
    });
    progressInput.addEventListener('change',()=>{
      const range=seekRange();
      // W2-27: never seek to the exact live edge; it stalls.
      if(range)try{video.currentTime=Math.min(range.end-2,range.start+(range.end-range.start)*Number(progressInput.value)/1000)}catch(_){}
      updatePlaybackControls();revealControls();
    });
    ['timeupdate','durationchange','loadedmetadata','playing','play','pause']
      .forEach(type=>video.addEventListener(type,updatePlaybackControls));

    function openSettingsMenu(section='video'){
      settingsSection=section;
      menuPanel.classList.add('settings-open');
      revealControls();
      menuTitle.textContent='Player settings';menuItems.innerHTML='';
      const tabs=document.createElement('div');tabs.className='nca-settings-tabs';
      for(const [key,label] of [['video','VIDEO'],['audio','AUDIO'],['subtitles','SUBTITLES'],['speed','SPEED']]){
        const tab=document.createElement('button');
        tab.type='button';tab.className='football-control'+(key===section?' selected':'');
        tab.textContent=label;tab.addEventListener('click',()=>openSettingsMenu(key));tabs.appendChild(tab);
      }
      menuItems.appendChild(tabs);
      const choice=(label,description,selected,apply)=>{
        const button=document.createElement('button');button.type='button';
        button.className='football-menu-item'+(selected?' current':'');
        button.innerHTML='<span class="football-menu-item-main"><span class="football-menu-item-label">'+
          escapeHtml(label)+'</span><span class="football-menu-item-sub">'+escapeHtml(description)+
          '</span></span>'+(selected?'<span class="football-menu-item-badge">✓</span>':'');
        button.addEventListener('click',()=>{apply();closePlayerMenu();updatePlaybackControls()});
        menuItems.appendChild(button);
      };
      if(section==='video'){
        for(const item of qualityChoices())
          choice(item.label,item.sub==='Adaptive quality'?'Adaptive quality':'Video track',item.selected,item.apply);
        if(!currentTracks.length)choice('Auto only','No manual video track exposed by stream.',false,()=>{});
      }else if(section==='audio'){
        const native=video.audioTracks;
        const languages=[...new Set(currentTracks.map(t=>t.language).filter(Boolean))];
        choice('Auto','Default audio',!video.dataset?.audioLanguage,()=>{
          if(video.dataset)video.dataset.audioLanguage='';
          // W2-28: Auto means the default (first) track, not whichever
          // track happens to be enabled right now.
          if(native&&native.length){
            for(let i=0;i<native.length;i++)native[i].enabled=i===0;
          }else if(typeof shakaPlayer?.selectAudioLanguage==='function'){
            const first=shakaPlayer.getAudioLanguages?.()[0]||languages[0];
            if(first)shakaPlayer.selectAudioLanguage(first);
          }
        });
        if(native&&native.length)for(let i=0;i<native.length;i++){
          const id=i,track=native[i],label=track.label||track.language||'Audio '+(i+1);
          choice(label,'Audio track',!!track.enabled,()=>{
            for(let j=0;j<native.length;j++)native[j].enabled=j===id;
            if(video.dataset)video.dataset.audioLanguage=track.language||label;
          });
        }else for(const lang of languages){
          choice(lang,'Audio language',video.dataset?.audioLanguage===lang,()=>{
            if(typeof shakaPlayer?.selectAudioLanguage==='function')shakaPlayer.selectAudioLanguage(lang);
            else if(shakaPlayer){const t=currentTracks.find(v=>v.language===lang);if(t)shakaPlayer.selectVariantTrack(t,true)}
            if(video.dataset)video.dataset.audioLanguage=lang;
          });
        }
      }else if(section==='subtitles'){
        const nativeTracks=video.textTracks;
        const shakaTracks=typeof shakaPlayer?.getTextTracks==='function'
          ? shakaPlayer.getTextTracks() : [];
        const anyShowing=
          (nativeTracks&&[...nativeTracks].some(track=>track.mode==='showing'))||
          shakaTracks.some(track=>track.active);
        choice('Off','Disable subtitles',!anyShowing,()=>{
          if(nativeTracks)for(let i=0;i<nativeTracks.length;i++)nativeTracks[i].mode='disabled';
          if(typeof shakaPlayer?.setTextTrackVisibility==='function')
            shakaPlayer.setTextTrackVisibility(false);
        });
        // De-duplicate by language: native + Shaka can expose the same
        // caption language twice (Viewer-26).
        const seenLanguages=new Set();
        let subtitleChoices=0;
        if(nativeTracks)for(let i=0;i<nativeTracks.length;i++){
          const id=i,track=nativeTracks[i];
          const language=[track.language,track.label,track.kind].join('|').toLowerCase();
          if(language&&seenLanguages.has(language))continue;
          if(language)seenLanguages.add(language);
          const label=[track.label||'Subtitles '+(i+1),track.language]
            .filter(Boolean).join(' · ');
          subtitleChoices++;
          choice(label,'Caption track',track.mode==='showing',()=>{
            for(let j=0;j<nativeTracks.length;j++)nativeTracks[j].mode=j===id?'showing':'disabled';
            if(typeof shakaPlayer?.setTextTrackVisibility==='function')
              shakaPlayer.setTextTrackVisibility(false);
          });
        }
        for(const track of shakaTracks){
          const language=[track.language,track.label,track.kind||track.roles].join('|').toLowerCase();
          if(language&&seenLanguages.has(language))continue;
          if(language)seenLanguages.add(language);
          const label=[track.label||'Subtitle track',track.language]
            .filter(Boolean).join(' · ');
          subtitleChoices++;
          choice(label,'Subtitle track',!!track.active,()=>{
            if(nativeTracks)for(let j=0;j<nativeTracks.length;j++)nativeTracks[j].mode='disabled';
            if(typeof shakaPlayer?.selectTextTrack==='function')shakaPlayer.selectTextTrack(track);
            if(typeof shakaPlayer?.setTextTrackVisibility==='function')
              shakaPlayer.setTextTrackVisibility(true);
          });
        }
        if(!subtitleChoices)
          choice(playerText('No subtitles in this stream','ဒီလိုင်းတွင် စာတန်းထိုး မရှိပါ'),
            '',false,()=>{});
      }else if(isIOS()){
        // W-12: iOS rate is normalised back to 1x for live stability;
        // do not offer speeds that silently snap back.
        choice('Normal · 1×','Speed is fixed on iPhone',true,()=>{});
      }else{
        for(const rate of [0.5,0.75,1,1.25,1.5,2]){
          choice(rate===1?'Normal · 1×':rate+'×','Playback speed',
            Math.abs((Number(video.playbackRate)||1)-rate)<.01,()=>{try{video.playbackRate=rate}catch(_){}});
        }
      }
      openMenuPanel();
    }
    // Back returns from Audio/Subtitles/Speed to the main Video settings.
    // Close always returns to the still-playing video without restarting it.
    menuBackButton.addEventListener('click',event=>{
      event.stopPropagation();
      if(menuPanel.classList.contains('settings-open') && settingsSection!=='video'){
        openSettingsMenu('video');
      }else{
        closePlayerMenu();
      }
    });
    menuCloseButton.addEventListener('click',event=>{
      event.stopPropagation();
      closePlayerMenu();
    });
    settingsButton.addEventListener('click',event=>{
      event.stopPropagation();
      if(menuPanel.classList.contains('hidden'))openSettingsMenu('video');
      else closePlayerMenu();
    });

    function escapeHtml(value){
      return String(value)
        .replaceAll('&','&amp;')
        .replaceAll('<','&lt;')
        .replaceAll('>','&gt;')
        .replaceAll('"','&quot;')
        .replaceAll("'","&#039;");
    }

    async function destroyPlayback(){
      const previousShaka=shakaPlayer, previousMpegts=mpegtsPlayer;
      shakaPlayer=null;mpegtsPlayer=null;
      if(frameRequest!==null){video.cancelVideoFrameCallback?.(frameRequest);frameRequest=null}
      if(activePlayingHandler){video.removeEventListener('playing',activePlayingHandler);activePlayingHandler=null}
      showMessage(''); currentTracks=[];
      try{video.pause()}catch(_){}
      video.onerror=null;
      try{video.removeAttribute('src');video.load()}catch(_){}
      if(previousMpegts){
        try{previousMpegts.pause()}catch(_){}
        try{previousMpegts.unload()}catch(_){}
        try{previousMpegts.detachMediaElement()}catch(_){}
        try{previousMpegts.destroy()}catch(_){}
      }
      // Complete earlier teardown before another player attaches to this video.
      playbackTeardown=playbackTeardown.catch(()=>{}).then(async()=>{
        if(previousShaka){try{await previousShaka.destroy()}catch(_){}}
      });
      await playbackTeardown;
    }

    function sourceType(source,urlOverride){
      // W2-26: extension comes from the URL pathname only; a query
      // value like ?file=x.mp4 must not reclassify the line. The
      // declared type still wins for extensionless protected routes.
      const extensionType=(value)=>{
        try{
          const path=new URL(String(value||''),'https://nca.invalid')
            .pathname.toLowerCase();
          if(path.endsWith('.m3u8'))return 'hls';
          if(path.endsWith('.mpd'))return 'dash';
          if(path.endsWith('.flv'))return 'flv';
          if(path.endsWith('.mp4'))return 'mp4';
        }catch(_){}
        return '';
      };
      const fromFinal=extensionType(urlOverride);
      if(fromFinal)return fromFinal;
      const declared=String(source.streamType||source.stream_type||'auto').toLowerCase();
      if(declared==='m3u8')return 'hls';
      if(declared==='mpd')return 'dash';
      if(['hls','dash','mp4','flv'].includes(declared))return declared;
      return extensionType(source.url)||'auto';
    }

    function updateServerButton(index){
      const primaryIndex=displayLineIndex(),source=sources[primaryIndex]||sources[index]||{};
      serverButton.textContent=safeLineLabel(source,primaryIndex);
      renderLineRail();
    }

    function fillQualityOptions(){
      const unique=new Map();
      currentTracks.forEach(track=>{
        const h=track.height||0, bw=track.bandwidth||0;
        if(h>0){
          const codec=String(track.videoCodec||track.codecs||'').split('.')[0];
          const lang=String(track.language||track.audioLanguage||'');
          const key=h+'|'+codec+'|'+lang, old=unique.get(key);
          if(!old||bw>(old.bandwidth||0)) unique.set(key,track);
        }
      });
      currentTracks=[...unique.values()]
        .sort((a,b)=>(b.height||0)-(a.height||0));
      // Preserve a manual quality across line switches when possible.
      const wanted=Number(qualityButton.dataset.manualHeight)||0;
      const wantedBandwidth=Number(qualityButton.dataset.manualBandwidth)||0;
      const sameHeight=currentTracks.filter(track=>track.height===wanted);
      const match=wanted?(sameHeight.sort((a,b)=>
        Math.abs((a.bandwidth||0)-wantedBandwidth)-Math.abs((b.bandwidth||0)-wantedBandwidth))[0]||null):null;
      if(match&&shakaPlayer){
        shakaPlayer.configure({abr:{enabled:false,restrictions:{maxHeight:10000}}});
        shakaPlayer.selectVariantTrack(match,true);
        qualityButton.textContent=wanted+'p';
        qualityButton.dataset.mode='manual';
        qualityButton.dataset.trackId=String(match.id);
        return;
      }
      if(wanted&&currentTracks.length){
        statusEl.textContent=playerText('Quality reset to Auto on this line',
          'ဒီလိုင်းတွင် quality ကို Auto ပြန်ထားသည်');
        qualityButton.dataset.manualHeight='';
      }
      const active=currentTracks.find(track=>track.active);
      qualityButton.textContent=active?.height?'Auto · '+active.height+'p':'Auto';
      qualityButton.dataset.mode='auto';
      qualityButton.dataset.trackId='';
    }

    async function loadSource(index,userSelected=false){
      if(!sources.length){await destroyPlayback();showMessage('No stream source.');return}
      if(userSelected){autoFallbackTried.clear();iosRecoveryAttempts.delete(index)}
      index=Math.max(0,Math.min(Number(index)||0,sources.length-1));
      const source=sources[index], url=String(routeOverrides.get(index)||source.url||'').trim(), type=sourceType(source,url);
      const support=sourceSupport(source);
      let engineReadyMs=0;

      currentSourceIndex=index;
      updateServerButton(index);
      closePlayerMenu();
      const token=++playbackToken;
      playbackAttemptStartedAt=playbackClock();activeBuffering=null;
      cancelPlaybackTimers();awaitingPlayToken=-1;
      await destroyPlayback();
      if(!isCurrentPlayback(token) || fallbackScheduledToken===token)return;
      beginBuffering(index,token);
      if(watchTappedAtMs>0&&!firstFrameReported&&typeof video.requestVideoFrameCallback==='function'){
        frameRequest=video.requestVideoFrameCallback(()=>{
          frameRequest=null;
          if(!isCurrentPlayback(token)||firstFrameReported)return;
          firstFrameReported=true;
          const elapsed=Date.now()-watchTappedAtMs;
          if(elapsed>=0&&elapsed<=300000)capturePlayerEvent('playback first frame',{tap_to_first_frame_ms:elapsed});
        });
      }
      const onPlaying=()=>{
        if(!isCurrentPlayback(token) || fallbackScheduledToken===token)return;
        clearPlaybackWatchdogs();awaitingPlayToken=-1;showMessage('');
        lastPlaybackTime=Number(video.currentTime);
        armProgressWatchdog(index,token);
        finishBuffering(index,token);
        if(playbackStartedToken===token)return;
        playbackStartedToken=token;
        capturePlayerEvent('playback started',{
          selected_index:index,
          line_count:sources.length,
          stream_type:type,
          startup_ms:Math.max(0,Math.round(playbackClock()-playbackAttemptStartedAt)),
          engine_ready_ms:engineReadyMs,
          resolution:/^(\d{3,4}p|auto|hd|sd|fhd|uhd|4k)$/i.test(String(source.resolution||''))
            ? String(source.resolution).toLowerCase() : 'unknown',
          health_status:['healthy','unknown','slow','failed'].includes(source.healthStatus||source.health_status)
            ? (source.healthStatus||source.health_status) : 'unknown'
        });
      };
      activePlayingHandler=onPlaying;
      video.addEventListener('playing',onPlaying);
      if(!url){await fallbackToNextLine(index,'This line has no stream URL',token,'empty_source');return}
      if(!support.ok){
        await fallbackToNextLine(index,support.reason,token,'unsupported_browser');
        return;
      }
      try{
        const engineStartedAt=playbackClock();
        await ensurePlayerEngine(type,url);
        engineReadyMs=Math.max(0,Math.round(playbackClock()-engineStartedAt));
        // W-08: route-fallback deadline starts after engine-ready, so a
        // slow engine download cannot abandon a healthy Cloudflare line
        // for the Vercel relay before its manifest was requested.
        armStartupWatchdog(index,token);
        if(!isCurrentPlayback(token) || fallbackScheduledToken===token)return;
        if(type==='flv'){
          if(!window.mpegts||!mpegts.isSupported())throw new Error('FLV is not supported by this browser.');
          mpegtsPlayer=mpegts.createPlayer(
            {type:'flv',isLive:true,url},
            {
              enableWorker:true,
              enableWorkerForMSE:isIOS(),
              enableStashBuffer:true,
              stashInitialSize:128*1024,
              isLive:true,
              liveBufferLatencyChasing:true,
              liveSync:true,
              liveBufferLatencyMaxLatency:8,
              liveBufferLatencyMinRemain:2,
              lazyLoad:false,
              autoCleanupSourceBuffer:true,
              autoCleanupMaxBackwardDuration:30,
              autoCleanupMinBackwardDuration:10
            }
          );
          mpegtsPlayer.on(mpegts.Events.ERROR,()=>{
            if(retryIOSSource(index,token))return;
            fallbackToNextLine(index,'FLV line stopped responding',token,'flv_error');
          });
          mpegtsPlayer.attachMediaElement(video);
          mpegtsPlayer.load();
          // W3-14: a Vercel-relayed FLV connection is capped at 180s by
          // the function; reconnect the same line at ~165s instead of
          // dying mid-match. Cloudflare/direct FLV is left alone.
          try{
            if(new URL(url).hostname==='nca25-live-relay.vercel.app'){
              const flvToken=token,flvIndex=index;
              if(flvReconnectTimer!==null)clearTimeout(flvReconnectTimer);
              flvReconnectTimer=setTimeout(()=>{
                flvReconnectTimer=null;
                if(!isCurrentPlayback(flvToken)||
                    !overlay.classList.contains('open'))return;
                // W-11: never resurrect a paused/background FLV line
                // (unless background play is on); reconnect on resume.
                if(video.paused||(document.hidden&&!viewerPrefs.backgroundPlay)){
                  flvReconnectPending={token:flvToken,index:flvIndex};
                  return;
                }
                loadSource(flvIndex,false);
              },165000);
            }
          }catch(_){}
          video.defaultPlaybackRate=1;
          video.playbackRate=1;
          await requestVideoPlay(index,token);return;
        }
        if(type==='hls' &&
            isIOS() &&
            video.canPlayType('application/vnd.apple.mpegurl')){
          video.onerror=()=>{
            if(retryIOSSource(index,token))return;
            fallbackToNextLine(
              index,
              'HLS line failed in this browser',
              token,
              'native_hls_error',
              safeErrorDetails(video.error)
            );
          };
          video.defaultPlaybackRate=1;
          video.playbackRate=1;
          video.src=url;
          video.load();
          await requestVideoPlay(index,token);
          return;
        }
        if(type==='hls'||type==='dash'){
          if(!window.shaka)throw new Error('Web streaming engine did not load.');
          shaka.polyfill.installAll();
          if(!shaka.Player.isBrowserSupported())throw new Error('This browser does not support DASH/HLS through the web player.');
          const player=new shaka.Player();
          shakaPlayer=player;
          await player.attach(video);
          if(!isCurrentPlayback(token) || fallbackScheduledToken===token)return;
          const iosDash=isIOS() && type==='dash';
          const shakaConfig={
            // Begin on a modest rendition on mobile links. ABR can raise
            // quality after measuring real segment throughput; Auto stays on.
            // W3-10: default ABR cap by viewport/connection (720p on
            // phones and slow/unknown links, 1080p desktop); a manual
            // quality pick lifts the cap below.
            abr:{enabled:true, defaultBandwidthEstimate:dataSaver()?400000:800000,
              restrictions:{maxHeight:defaultMaxHeight()}},
            manifest:{
              retryParameters:{
                maxAttempts:2,
                baseDelay:iosDash?250:300,
                backoffFactor:1.45,
                fuzzFactor:.2,
                timeout:6000
              },
              dash:{
                autoCorrectDrift:true
              }
            },
            streaming:{
              // Mobile Safari should start quickly and keep a modest buffer.
              // The previous 36s/8s iOS goals delayed recovery and could make
              // VPN jitter look like slow-motion playback.
              rebufferingGoal:2,
              bufferingGoal:12,
              bufferBehind:iosDash?8:10,
              segmentPrefetchLimit:iosDash?2:1,
              updateIntervalSeconds:1,
              safeSeekEndOffset:iosDash?3:0,
              stallEnabled:true,
              stallThreshold:iosDash?2:1,
              stallSkip:.1,
              allowMediaSourceRecoveries:true,
              minTimeBetweenRecoveries:iosDash?2:5,
              retryParameters:{
                maxAttempts:2,
                baseDelay:iosDash?250:300,
                backoffFactor:1.45,
                fuzzFactor:.2,
                timeout:6000
              }
            }
          };
          if(iosDash){
            // A 2s MPD live delay leaves too little data ahead of Safari's
            // playhead when a segment or its WebCrypto decryption is delayed.
            shakaConfig.manifest.defaultPresentationDelay=20;
            shakaConfig.manifest.dash.ignoreSuggestedPresentationDelay=true;
            shakaConfig.streaming.rebufferingGoal=4;
            shakaConfig.streaming.bufferingGoal=20;
            shakaConfig.streaming.segmentPrefetchLimit=3;
            shakaConfig.abr={
              enabled:true,
              useNetworkInformation:false,
              defaultBandwidthEstimate:900000,
              switchInterval:6,
              restrictions:{maxHeight:720}
            };
          }
          player.configure(shakaConfig);
          // W3-10: a 403/404/410 manifest or segment will not heal on
          // retry; fail fast to line fallback instead of re-requesting
          // through the relay.
          try{
            player.getNetworkingEngine?.().registerResponseFilter((type,response)=>{
              if([403,404,410].includes(response?.status)){
                throw new shaka.util.Error(
                  shaka.util.Error.Severity.CRITICAL,
                  shaka.util.Error.Category.NETWORK,
                  shaka.util.Error.Code.BAD_HTTP_STATUS,
                  response.uri,response.status,response.data,response.headers,type);
              }
            });
          }catch(_){}
          const inlinePair=inlineClearKeys.get(source)||{};
          const rawKeyId=inlinePair.keyId||'';
          const rawKeyData=inlinePair.keyData||'';
          // W-11: never silently mutate a key by stripping non-hex chars.
          // Inline pairs are legacy-only (old APK/backend); a malformed
          // pair is ignored when a license URL exists, else rejected.
          const inlineValid=/^[0-9a-f]{32}$/i.test(rawKeyId)&&/^[0-9a-f]{32}$/i.test(rawKeyData);
          const licenseUrl=clearKeyLicenseUrl(source,index);
          let licensedKeys=null;
          // W3-11/C3 gate: when a license URL exists the inline pair is
          // ignored completely (and scrubbed) - the encrypted session is
          // the only key path. Inline pairs remain accepted only for
          // legacy lines with no license URL, so old-APK-era lines keep
          // playing until that population is gone.
          let keyId=!licenseUrl&&inlineValid?rawKeyId.toLowerCase():'';
          let keyData=!licenseUrl&&inlineValid?rawKeyData.toLowerCase():'';
          if(licenseUrl){try{delete source.keyData;delete source.key_data;}catch(_){}
            const licensed=await fetchClearKeyLicense(licenseUrl);
            if(!isCurrentPlayback(token)||fallbackScheduledToken===token)return;
            if(licensed){keyId=licensed.keyId;keyData=licensed.keyData;licensedKeys=licensed.clearKeys}
          }
          if((keyId&&keyData)||licenseUrl){
            if(keyId&&keyData&&(keyId.length!==32||keyData.length!==32)){
              throw new Error('Invalid ClearKey format.');
            }
            const drmConfig={retryParameters:{maxAttempts:2,baseDelay:300,backoffFactor:2,fuzzFactor:.2,timeout:6000}};
            if(keyId&&keyData){
              drmConfig.clearKeys=licensedKeys||{[keyId]:keyData};
              // Do not keep key material sitting on the source object.
              try{delete source.keyData;delete source.key_data;}catch(_){}
            }else if(licenseUrl){
              // W-10: license server only when the fetched-key path did
              // not already pay for the license request (no double fetch
              // through the relay).
              drmConfig.servers={'org.w3.clearkey':licenseUrl};
            }
            if(iosDash&&keyId&&keyData){
              const toBase64=hex=>btoa(hex.match(/../g)
                .map(byte=>String.fromCharCode(parseInt(byte,16))).join(''))
                .replace(/\+/g,'-').replace(/\//g,'_').replace(/=+$/,'');
              const softwareKeys=Object.entries(licensedKeys||{[keyId]:keyData})
                .map(([id,data])=>[toBase64(id),toBase64(data)]);
              // Shaka 5.2 rebuilds DrmInfo on live MPD updates without keeping
              // its WebCrypto key map. A reused license session does not fill
              // it again, so restore the supplied key after each MPD update.
              const retainSoftwareKey=()=>{
                if(!isCurrentPlayback(token))return;
                const drmInfo=player.drmInfo();
                if(drmInfo && drmInfo.keySystem==='org.w3.clearkey'){
                  if(!drmInfo.clearKeys)drmInfo.clearKeys=new Map();
                  for(const [id,data] of softwareKeys)drmInfo.clearKeys.set(id,data);
                }
              };
              player.addEventListener('manifestupdated',retainSoftwareKey);
              player.addEventListener('drmsessionupdate',retainSoftwareKey);
            }
            if(!isIOS()) drmConfig.preferredKeySystems=['org.w3.clearkey'];
            player.configure({drm:drmConfig});
          }
          player.addEventListener('error',event=>{
            if(!isCurrentPlayback(token) || fallbackScheduledToken===token)return;
            const detail=event&&event.detail?event.detail:{};
            const recoverable=
              detail.handled===true ||
              detail.severity===1 ||
              (window.shaka &&
               shaka.util &&
               shaka.util.Error &&
               shaka.util.Error.Severity &&
               detail.severity===shaka.util.Error.Severity.RECOVERABLE);
            if(recoverable){
              // A recovered manifest/network warning is not necessarily a
              // playback stall. Count buffering only while media is missing.
              if(video.readyState<3 && !video.paused)beginBuffering(index,token);
              armStallWatchdog();
              return;
            }
            playbackFailure(detail,index,token);
          });
          const manifestMime=type==='dash'?'application/dash+xml':'application/vnd.apple.mpegurl';
          await player.load(url,undefined,manifestMime);
          if(!isCurrentPlayback(token) || fallbackScheduledToken===token)return;
          currentTracks=player.getVariantTracks(); fillQualityOptions();
          // W-16: keep the Auto label honest across ABR switches.
          const onAdaptation=()=>{
            if(qualityButton.dataset.mode==='manual')return;
            const active=(player.getVariantTracks?.()||[]).find(track=>track.active);
            if(active?.height)qualityButton.textContent='Auto · '+active.height+'p';
          };
          player.addEventListener('adaptation',onAdaptation);
          player.addEventListener('variantchanged',onAdaptation);
          await requestVideoPlay(index,token);return;
        }
        video.src=url;
        video.onerror=()=>fallbackToNextLine(index,'Browser video playback failed',token,'native_video_error',safeErrorDetails(video.error));
        await requestVideoPlay(index,token);
      }catch(error){
        await playbackFailure(error,index,token);
      }
    }

    const retryLineButton=document.getElementById('football-player-retry-line');
    retryLineButton.textContent=playerText('Retry','ပြန်စမ်းမယ်');
    retryLineButton.addEventListener('click',event=>{
      event.stopPropagation();
      loadSource(currentSourceIndex,true);
    });
    const chooseLineButton=document.getElementById('football-player-choose-line');
    chooseLineButton.textContent=chooseLineTitle;
    chooseLineButton.addEventListener('click',event=>{
      event.stopPropagation();
      openLineMenu();
    });
    serverButton.addEventListener('click',event=>{
      event.stopPropagation();
      if(menuPanel.classList.contains('hidden')) openLineMenu();
      else closePlayerMenu();
    });
    qualityButton.addEventListener('click',event=>{
      event.stopPropagation();
      if(menuPanel.classList.contains('hidden')) openQualityMenu();
      else closePlayerMenu();
    });
    let playerOpener=null, playerHistoryPushed=false, playerHistorySuppressUntil=0;
    let inertedElements=[];
    // W2-6: aria-modal dialog: background app is inert while open.
    function setBackgroundInert(on){
      try{
        if(on){
          // Merge, never replace: a reopen during an async close finds
          // the background already inert and must keep the original
          // list so the eventual close can undo it.
          for(const el of [...(document.body?.children||[])])
            if(el!==overlay&&el.tagName!=='SCRIPT'&&
                !inertedElements.includes(el))inertedElements.push(el);
          for(const el of inertedElements)el.inert=true;
        }else{
          for(const el of inertedElements)el.inert=false;
          inertedElements=[];
        }
      }catch(_){inertedElements=[];}
    }
    closeButton.addEventListener('click',async()=>{
      // V2-35/W2-29: a reopen during async close wins; stale close stops.
      const closeGen=++openGeneration;
      const generation=++playerGeneration;
      const stale=()=>generation!==playerGeneration||openGeneration!==closeGen;
      capturePlayerEvent('playback closed',{
        selected_index:currentSourceIndex,
        line_count:sources.length,
        buffering_episodes:bufferingEventCount,
        buffering_total_ms:bufferingTotalMs
      });
      bufferingEventCount=0;bufferingTotalMs=0;
      try{
        if(document.pictureInPictureElement&&document.exitPictureInPicture)
          await document.exitPictureInPicture();
        if(video.webkitPresentationMode==='picture-in-picture')
          video.webkitSetPresentationMode?.('inline');
      }catch(_){}
      if(stale())return;
      clearManualRotation();
      resetSessionState();
      setBackgroundInert(false);
      sources=[];clearKeyLicenseCache.clear();routeOverrides.clear();
      routeLicenseOverrides.clear();autoFallbackTried.clear();routeStage.clear();
      if(sleepTimer!==null){clearTimeout(sleepTimer);sleepTimer=null}
      if(playerOpener&&document.contains?.(playerOpener)){
        try{playerOpener.focus()}catch(_){}
      }
      playerOpener=null;
      ++playbackToken;cancelPlaybackTimers();awaitingPlayToken=-1;activeBuffering=null;currentSessionId='';
      if(controlsTimer)clearTimeout(controlsTimer);
      try{
        if(video.webkitDisplayingFullscreen && video.webkitExitFullscreen){
          video.webkitExitFullscreen();
        }
      }catch(_){}
      try{
        if(document.fullscreenElement && document.exitFullscreen){
          await document.exitFullscreen();
        }
      }catch(_){}
      if(stale())return;
      if(typeof screen!=='undefined' &&
          screen.orientation &&
          typeof screen.orientation.unlock==='function'){
        try{screen.orientation.unlock()}catch(_){}
      }
      overlay.classList.remove('open');
      overlay.setAttribute('aria-hidden','true');
      if(stale())return;
      await destroyPlayback();
      if(stale())return;
      // W3-19: manual close consumes our own history entry so the next
      // open pushes a fresh one and Back closes the player, not the app.
      if(playerHistoryPushed){
        playerHistoryPushed=false;
        // W2-29: suppress only the popstate this back() causes, and
        // only briefly; a stale flag must not eat a later real Back.
        playerHistorySuppressUntil=Date.now()+1000;
        try{window.history.back();}catch(_){playerHistorySuppressUntil=0;}
      }
    });
    const isVideoSurface=target=>target===video||target===videoWrap||target===videoFrame;
    let surfaceTap=null;
    overlay.addEventListener('pointerdown',event=>{
      surfaceTap=event.isPrimary && event.button===0 && isVideoSurface(event.target)
        ? {id:event.pointerId,x:event.clientX,y:event.clientY} : null;
    });
    overlay.addEventListener('pointercancel',()=>{surfaceTap=null});
    const movedBeyondTap=(event,tap)=>
      Math.hypot(event.clientX-tap.x,event.clientY-tap.y)>12;
    overlay.addEventListener('pointermove',event=>{
      if(surfaceTap && event.pointerId===surfaceTap.id && movedBeyondTap(event,surfaceTap))
        surfaceTap=null;
      // Touch movement must NOT force visible controls after a tap hides them.
      if(overlay.classList.contains('open') &&
         event.buttons===0 && (event.pointerType==='mouse' || !event.pointerType) && !isIOS())
        revealControls();
    });
    overlay.addEventListener('pointerup',event=>{
      const tap=surfaceTap;
      surfaceTap=null;
      if(tap && event.pointerId===tap.id && isVideoSurface(event.target) && !movedBeyondTap(event,tap)){
        if(!menuPanel.classList.contains('hidden')) {
          closePlayerMenu(); // Settings/chooser is a deliberate, pinned action.
          return;
        }
        const bar=document.getElementById('football-player-topbar');
        if(bar.classList.contains('controls-hidden')) revealControls();
        else {
          if(controlsTimer)clearTimeout(controlsTimer);
          controlsTimer=null;
          hideControls();
        }
      }
    });
    overlay.addEventListener('click',event=>{
      // Interacting with a control restarts the idle timer.
      const id=event.target?.id||'';
      if(overlay.classList.contains('open') &&
         id && id!=='football-player-video' &&
         id!=='football-player-video-wrap' &&
         id!=='football-player-video-frame') {
        revealControls();
      }
    });
    function applyDisplayMode(mode){
      displayMode=['fit','full','zoom'].includes(mode)?mode:'fit';
      video.classList.remove('mode-fit','mode-full','mode-zoom');
      video.classList.add('mode-'+displayMode);
      fitButton.textContent=displayMode==='fit'?'Fit':displayMode==='full'?'Full':'Zoom';
      layoutVideoFrame();
    }
    fitButton.addEventListener('click',()=>{
      applyDisplayMode(displayMode==='fit'?'full':displayMode==='full'?'zoom':'fit');
    });
    function clearManualRotation(){
      manualRotation=0;

      // Manual iOS fallback rotates the whole player canvas, not only the
      // <video>. Reset every temporary viewport override here.
      overlay.style.inset='';
      overlay.style.top='';
      overlay.style.left='';
      overlay.style.right='';
      overlay.style.bottom='';
      overlay.style.width='';
      overlay.style.height='';
      overlay.style.transform='';
      overlay.style.transformOrigin='';

      video.style.transform='';
      video.style.width='100%';
      video.style.height='100%';
      rotateButton.setAttribute('aria-label','Rotate video');
    }

    function applyManualRotation(){
      const angle=((manualRotation%360)+360)%360;

      // iPhone Safari usually cannot lock screen.orientation. Rotating only
      // the <video> leaves the toolbar & player canvas in portrait, producing
      // a sideways oversized image. Rotate the complete overlay and swap its
      // viewport dimensions instead.
      video.style.transform='';
      video.style.width='100%';
      video.style.height='100%';

      if(!angle){
        overlay.style.inset='';
        overlay.style.top='';
        overlay.style.left='';
        overlay.style.right='';
        overlay.style.bottom='';
        overlay.style.width='';
        overlay.style.height='';
        overlay.style.transform='';
        overlay.style.transformOrigin='';
      }else{
        const viewport=window.visualViewport;
        const w=Math.max(
          1,
          Math.round(viewport?.width||document.documentElement.clientWidth||window.innerWidth||1)
        );
        const h=Math.max(
          1,
          Math.round(viewport?.height||document.documentElement.clientHeight||window.innerHeight||1)
        );
        const quarterTurn=angle===90||angle===270;

        overlay.style.inset='auto';
        overlay.style.top='50%';
        overlay.style.left='50%';
        overlay.style.right='auto';
        overlay.style.bottom='auto';
        overlay.style.width=(quarterTurn?h:w)+'px';
        overlay.style.height=(quarterTurn?w:h)+'px';
        overlay.style.transformOrigin='center center';
        overlay.style.transform='translate(-50%,-50%) rotate('+angle+'deg)';
      }

      rotateButton.setAttribute('aria-label',angle?'Rotate video ('+angle+'°)':'Rotate video');
    }

    async function rotatePlayer(){
      revealControls();
      try{
        const orientation=
          typeof screen!=='undefined' ? screen.orientation : null;
        if(orientation && typeof orientation.lock==='function'){
          if(!document.fullscreenElement && overlay.requestFullscreen){
            await overlay.requestFullscreen();
          }
          const landscape=String(orientation.type||'').startsWith('landscape');
          await orientation.lock(landscape?'portrait-primary':'landscape');
          clearManualRotation();
          return;
        }
      }catch(_){}

      manualRotation=(manualRotation+90)%360;
      applyManualRotation();
    }

    rotateButton.addEventListener('click',rotatePlayer);
    fullscreenButton.addEventListener('click',async()=>{
      try{
        if(isIOS()){
          // iPhone Safari cannot fullscreen the custom player container.
          // Enter native <video> fullscreen so Safari's address bar and
          // bottom browser toolbar are actually removed.
          if(video.webkitDisplayingFullscreen &&
              typeof video.webkitExitFullscreen==='function'){
            video.webkitExitFullscreen();
            return;
          }

          const enterNativeFullscreen=
            video.webkitEnterFullscreen||video.webkitEnterFullScreen;
          if(typeof enterNativeFullscreen==='function'){
            clearManualRotation();
            enterNativeFullscreen.call(video);
            return;
          }
        }

        // Other browsers can fullscreen the whole NCA player so custom line
        // and quality controls remain available.
        if(!document.fullscreenElement){
          if(overlay.requestFullscreen)await overlay.requestFullscreen();
        }else if(document.exitFullscreen){
          await document.exitFullscreen();
        }
      }catch(_){}
      revealControls();
    });
    // Forward the tap synchronously to preserve iOS's fullscreen user gesture.
    iosFullscreenButton.addEventListener('click',()=>fullscreenButton.click());

    video.addEventListener('webkitbeginfullscreen',()=>{
      fullscreenButton.textContent='Exit';
      iosFullscreenButton.setAttribute('aria-label','Exit fullscreen');
    });
    video.addEventListener('webkitendfullscreen',()=>{
      fullscreenButton.textContent='Fullscreen';
      iosFullscreenButton.setAttribute('aria-label','Enter fullscreen');
      layoutVideoFrame();
      revealControls();
    });
    document.addEventListener('fullscreenchange',()=>{
      fullscreenButton.textContent=document.fullscreenElement?'Exit':'Fullscreen';
      if(!document.fullscreenElement &&
          typeof screen!=='undefined' &&
          screen.orientation &&
          typeof screen.orientation.unlock==='function'){
        try{screen.orientation.unlock()}catch(_){}
      }
      if(manualRotation)applyManualRotation();
      layoutVideoFrame();
      if(overlay.classList.contains('open')) revealControls();
    });
    if(typeof screen!=='undefined' && screen.orientation){
      screen.orientation.addEventListener?.('change',()=>{
        if(manualRotation)applyManualRotation();
        layoutVideoFrame();
        if(overlay.classList.contains('open')) revealControls();
      });
    }
    window.addEventListener?.('resize',()=>{
      if(manualRotation)applyManualRotation();
      layoutVideoFrame();
    });
    video.addEventListener('loadedmetadata',layoutVideoFrame);
    video.addEventListener('resize',layoutVideoFrame);
    if(typeof window.ResizeObserver==='function'){
      new window.ResizeObserver(layoutVideoFrame).observe(videoWrap);
    }
    window.addEventListener?.('popstate',()=>{
      if(playerHistorySuppressUntil&&Date.now()<playerHistorySuppressUntil){
        playerHistorySuppressUntil=0;
        // A reopen raced the manual-close back(): that popstate ate
        // the new session's entry, so restore it.
        if(playerHistoryPushed&&overlay.classList.contains('open')){
          try{window.history.pushState({ncaPlayer:true},'')}catch(_){}
        }
        return;
      }
      playerHistorySuppressUntil=0;
      if(playerHistoryPushed&&overlay.classList.contains('open')){
        playerHistoryPushed=false;
        closeButton.click();
      }
    });
    document.addEventListener('keydown',event=>{
      if(!overlay.classList.contains('open'))return;
      // W2-23: browser/OS chords (Ctrl/Cmd/Alt+key) are not player
      // shortcuts.
      if(event.metaKey||event.ctrlKey||event.altKey)return;
      if(event.key==='Escape'&&!document.fullscreenElement){
        // W2-23: Esc closes the topmost layer first: help, then menu,
        // then the player.
        const help=document.getElementById('football-player-shortcuts');
        if(help&&!help.hidden)help.hidden=true;
        else if(!menuPanel.classList.contains('hidden'))closePlayerMenu();
        else closeButton.click();
        return;
      }
      if(event.key==='Tab'){
        // W2-6: focus stays inside the modal player (menu when open,
        // otherwise the player controls).
        const scope=!menuPanel.classList.contains('hidden')?menuPanel:overlay;
        const focusable=[...(scope.querySelectorAll?.(
          'button:not([disabled]),input:not([disabled]),video[controls]')||[])]
          .filter(el=>!el.hidden&&el.offsetParent!==null);
        if(!focusable.length)return;
        const first=focusable[0],last=focusable[focusable.length-1];
        if(!focusable.includes(document.activeElement)){
          event.preventDefault();first.focus();
        }else if(event.shiftKey&&document.activeElement===first){
          event.preventDefault();last.focus();
        }else if(!event.shiftKey&&document.activeElement===last){
          event.preventDefault();first.focus();
        }
        return;
      }
      // W-17 keyboard shortcuts (not while typing or in a menu).
      const targetTag=String(event.target?.tagName||'').toLowerCase();
      if(['input','textarea','select'].includes(targetTag)||
          !menuPanel.classList.contains('hidden'))return;
      const key=String(event.key||'').toLowerCase();
      // V44: Space/Enter on a focused button keeps native activation
      // (no double toggle); j/l seek like the skip buttons.
      if((key===' '||key==='enter')&&targetTag==='button')return;
      if(key==='?'){const help=document.getElementById('football-player-shortcuts');if(help)help.hidden=!help.hidden;revealControls()}
      else if(key===' '||key==='k'){event.preventDefault();playPauseButton.click()}
      else if(key==='f')fullscreenButton.click();
      else if(key==='m'){video.muted=!video.muted;revealControls()}
      else if(key==='arrowleft'||key==='j')skipBackButton.click();
      else if(key==='arrowright'||key==='l')skipNextButton.click();
    });
    function normalizeIOSPlaybackRate(){
      if(!isIOS())return;
      // Shaka holds playback at zero while buffering. Forcing it back to one
      // makes its rate controller set zero again, creating an event loop that
      // can freeze or reload the iPhone tab before the MPD starts playing.
      if(video.playbackRate===0)return;
      if(!Number.isFinite(video.playbackRate) || Math.abs(video.playbackRate-1)>0.005){
        video.defaultPlaybackRate=1;
        video.playbackRate=1;
      }
    }
    video.addEventListener('ratechange',normalizeIOSPlaybackRate);
    video.addEventListener('playing',normalizeIOSPlaybackRate);
    video.addEventListener('loadedmetadata',normalizeIOSPlaybackRate);
    video.addEventListener('loadedmetadata',()=>{
      if(startPositionSeconds>0&&Number.isFinite(video.duration)&&
          video.duration>startPositionSeconds+5){
        try{video.currentTime=startPositionSeconds}catch(_){}
      }
      startPositionSeconds=0;
      if(viewerPrefs.statsForNerds){
        statusEl.textContent='line '+(currentSourceIndex+1)+'/'+sources.length+
          ' · '+video.videoWidth+'x'+video.videoHeight;
      }
    });

    video.addEventListener('waiting',()=>{
      if(!overlay.classList.contains('open'))return;
      armStallWatchdog();
      beginBuffering(currentSourceIndex,playbackToken);
    });
    video.addEventListener('stalled',armStallWatchdog);
    video.addEventListener('timeupdate',()=>{
      if(!isCurrentPlayback(playbackToken) ||
          playbackStartedToken!==playbackToken || video.paused)return;
      const now=Number(video.currentTime);
      if(now>lastPlaybackTime+0.05){
        finishBuffering(currentSourceIndex,playbackToken);
        if(stallTimer!==null){clearTimeout(stallTimer);stallTimer=null}
      }
      lastPlaybackTime=now;
    });
    video.addEventListener('play',()=>{
      if(flvReconnectPending&&!document.hidden&&
          isCurrentPlayback(flvReconnectPending.token)&&
          overlay.classList.contains('open')){
        const pending=flvReconnectPending;flvReconnectPending=null;
        loadSource(pending.index,false);
      }
    });
    video.addEventListener('pause',()=>{
      activeBuffering=null;
      statusEl.textContent='';
      if(stallTimer!==null)clearTimeout(stallTimer);
      stallTimer=null;
      clearProgressWatchdog();
    });
    document.addEventListener('visibilitychange',()=>{
      if(document.hidden){
        activeBuffering=null;
        statusEl.textContent='';
        // Pause cleanly in background unless PiP is showing the video.
        // W3-28: audio-only lines (no video track / audio stream type)
        // keep playing in the background like a radio.
        const audioOnly=video.readyState>0&&video.videoWidth===0&&
          video.videoHeight===0;
        if(overlay.classList.contains('open')&&!video.paused&&
           !document.pictureInPictureElement&&
           video.webkitPresentationMode!=='picture-in-picture'&&
           !viewerPrefs.backgroundPlay&&
           !audioOnly){
          pausedForHidden=true;
          try{video.pause()}catch(_){}
        }
      }else if(pausedForHidden&&overlay.classList.contains('open')){
        pausedForHidden=false;
        revealControls();
        showMessage(playerText('Paused in background. Tap Play, or Back to live.',
          'နောက်ကွယ်တွင် ရပ်ထားသည်။ Play သို့မဟုတ် Live သို့ နှိပ်ပါ။'));
      }
    });
    video.addEventListener('ended',()=>{
      if(!isCurrentPlayback(playbackToken))return;
      capturePlayerEvent('playback ended',{
        selected_index:currentSourceIndex,
        line_count:sources.length
      });
      const token=playbackToken,index=currentSourceIndex;
      if(isIOSRecoverableSource(index)&&retryIOSSource(index,token))return;
      fallbackToNextLine(index,'Live stream ended',token,'stream_ended');
    });

    window.updateFootballPlayerSources=(sourcesJson,sessionId)=>{
      if(!currentSessionId||String(sessionId||'')!==currentSessionId||
          !overlay.classList.contains('open'))return;
      let incoming;
      try{incoming=JSON.parse(String(sourcesJson||'[]').slice(0,262144))}catch(_){return}
      if(!Array.isArray(incoming)||incoming.length>64)return;
      if(incoming.some(source=>!source||!source.url||
          String(source.url).length>4096))return;
      // V-13: identity-set merge; reordered prefix still adds backups.
      const fields=['id','lineId','linkId','url','streamType','referer','origin','userAgent','keyId','hasClearKey','clearkeyLicenseUrl','routeFallbackUrl','routeFallbackLicenseUrl','routeFallback2Url','routeFallback2LicenseUrl'];
      const identity=source=>fields.map(f=>String(source?.[f]??'')).join('\u0001');
      const known=new Set(sources.map(identity));
      let changed=false;
      for(const source of incoming){
        if(sources.length>=64)break;
        if(known.has(identity(source)))continue;
        known.add(identity(source));
        sources.push(scrubInlineClearKey(source));
        changed=true;
      }
      if(!changed)return;
      updateServerButton(currentSourceIndex);
      if(!menuPanel.classList.contains('hidden')&&menuTitle.textContent===chooseLineTitle)openLineMenu();
    };

    function preconnectMediaRoute(value){
      let origin;
      try{origin=new URL(String(value||'')).origin}catch(_){return}
      // W3-9/W-18: warm either Cloudflare host, never the Vercel
      // relay for a maybe-play.
      if(!['https://football-api.nyeinchanaung.us.ci',
            'https://football-api.nyeinchanaung.ccwu.cc'].includes(origin)||
          warmedMediaRoutes.has(origin))return;
      warmedMediaRoutes.add(origin);
      const link=document.createElement('link');
      link.rel='preconnect';link.href=origin;link.crossOrigin='anonymous';
      document.head.appendChild(link);
    }

    window.prewarmFootballPlayer=(sourcesJson)=>{
      let incoming=[];
      try{
        // W-18: same input caps as open/update.
        const parsed=JSON.parse(String(sourcesJson||'[]').slice(0,262144));
        if(Array.isArray(parsed))incoming=parsed
          .filter(source=>source&&source.url&&String(source.url).length<=4096)
          .slice(0,64);
      }catch(_){return}
      // W-07/W3-9: never download an engine on metered/data-saver links,
      // or when the connection class is unknown (Safari/Firefox expose no
      // navigator.connection), just because a chooser opened. Preconnect
      // only in those cases; the engine loads on actual Watch.
      if(incoming.length)preconnectMediaRoute(incoming[0].url);
      if(dataSaver()||!navigator.connection)return;
      const playable=source=>['hls','dash','flv'].includes(sourceType(source));
      // Only the recommended first line's engine, not any later candidate.
      const candidate=playable(incoming[0]||{})?incoming[0]:null;
      if(!candidate)return;
      // Load only the decoder script. No manifest, media URL, headers or key
      // material is requested until the user actually opens a line.
      ensurePlayerEngine(sourceType(candidate),String(candidate.url||''))
        .catch(()=>{});
    };

    window.openFootballPlayer=async(sourcesJson,selectedIndex,title,matchId,sessionId,tappedAt,startPos,score,prefsJson)=>{
      ++openGeneration;
      ++playerGeneration;
      resetSessionState();
      watchTappedAtMs=Number(tappedAt)||0;firstFrameReported=false;
      startPositionSeconds=Math.max(0,Number(startPos)||0);
      scoreLabel=String(score||'').slice(0,80);
      try{viewerPrefs=JSON.parse(String(prefsJson||'{}'))||{}}catch(_){viewerPrefs={}}
      // V-35: manual quality/speed/audio never leak into a new match.
      qualityButton.dataset.mode='auto';qualityButton.dataset.trackId='';
      qualityButton.dataset.manualHeight='';qualityButton.dataset.manualBandwidth='';
      qualityButton.textContent='Auto';
      video.defaultPlaybackRate=1;video.playbackRate=1;
      if(video.dataset)video.dataset.audioLanguage='';
      if(sleepTimer!==null){clearTimeout(sleepTimer);sleepTimer=null}
      const sleepMinutes=Number(viewerPrefs.sleepTimerMinutes)||0;
      if(sleepMinutes>0){
        const gen=openGeneration;
        sleepTimer=setTimeout(()=>{
          sleepTimer=null;
          if(gen!==openGeneration||!overlay.classList.contains('open'))return;
          try{video.pause()}catch(_){}
          showMessage(playerText('Sleep timer: paused','Sleep timer: ရပ်ထားသည်'));
        },sleepMinutes*60000);
      }
      bufferingEventCount=0;bufferingTotalMs=0;
      playerOpener=document.activeElement||null;
      try{
        if(!playerHistoryPushed&&window.history?.pushState){
          window.history.pushState({ncaPlayer:true},'');
          playerHistoryPushed=true;
        }
      }catch(_){}
      // W-18 input caps: bounded count and URL length.
      try{
        const parsed=JSON.parse(String(sourcesJson||'[]').slice(0,262144));
        sources=Array.isArray(parsed)
          ? parsed.filter(x=>x&&x.url&&String(x.url).length<=4096)
              .slice(0,64).map(scrubInlineClearKey)
          : [];
      }catch(_){sources=[]}
      autoFallbackTried.clear();
      routeOverrides.clear();routeStage.clear();
      routeLicenseOverrides.clear();
      clearKeyLicenseCache.clear();
      iosRecoveryAttempts.clear();
      const safeMatchId=String(matchId||'').trim();
      currentMatchId=/^[A-Za-z0-9_:-]{1,128}$/.test(safeMatchId)?safeMatchId:'';
      currentSessionId=String(sessionId||'');
      titleEl.textContent=(String(title||'NCA')+
        (scoreLabel?' · '+scoreLabel:'')).slice(0,200);
      let startIndex=Math.max(0,Math.min(Number(selectedIndex)||0,sources.length-1));
      if(isIOS() && sources[startIndex]){
        const iosRank=(source)=>{
          const type=sourceType(source);
          const hasKey=hasClearKey(source);
          if(!sourceSupport(source).ok)return 99;
          if(type==='hls')return 0;
          if(type==='flv')return 1;
          if(type==='mp4')return 2;
          if(type==='dash'&&!hasKey)return 3;
          if(type==='auto')return 4;
          return 9;
        };
        if(iosRank(sources[startIndex])>=90){
          let best=-1,bestRank=100;
          sources.forEach((source,i)=>{
            const rank=iosRank(source);
            if(rank<bestRank){best=i;bestRank=rank}
          });
          if(best>=0) startIndex=best;
        }
      }
      currentSourceIndex=startIndex;
      video.controls=isIOS();
      updatePlaybackControls();
      updateServerButton(startIndex);
      applyDisplayMode('fit');
      clearManualRotation();
      syncIOSSystemRotationControls();
      overlay.classList.toggle('channel-player',sources[startIndex]?.portraitStart===true);
      overlay.classList.add('open');overlay.setAttribute('aria-hidden','false');{const help=document.getElementById('football-player-shortcuts');if(help)help.hidden=true;}
      setBackgroundInert(true);
      layoutVideoFrame();
      revealControls();
      try{closeButton.focus?.({preventScroll:true})}catch(_){}
      if(!sources.length){
        // W2-5: reopening with no lines must not leave the previous
        // session playing behind the empty state.
        ++playbackToken;cancelPlaybackTimers();
        await destroyPlayback();
        showMessage(playerText('No stream source.','လိုင်း မရှိပါ။'),true);
        return;
      }
      await loadSource(startIndex);
    };
  })();
