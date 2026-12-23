// Deferred web shell (checklist #10): analytics + PWA/banner used to be
// parser-blocking inline scripts in index.html. Deferred execution runs
// before DOMContentLoaded; the Dart analytics bridge is try/catch
// best-effort and the persisted opt-out is read here at load, so an
// early capture/toggle before this file runs is dropped, never fatal.
// The tiny startup script stays inline: it must define ncaAppBoot.fail
// before the async flutter_bootstrap can error.
    !function(t,e){var o,n,p,r;e.__SV||(window.posthog&&window.posthog.__loaded)||(window.posthog=e,e._i=[],e.init=function(i,s,a){function g(t,e){var o=e.split(".");2==o.length&&(t=t[o[0]],e=o[1]),t[e]=function(){t.push([e].concat(Array.prototype.slice.call(arguments,0)))}}p||((p=t.createElement("script")).type="text/javascript",p.crossOrigin="anonymous",p.async=!0,p.src=s.api_host.replace(".i.posthog.com","-assets.i.posthog.com")+"/static/array.js",p.onerror=function(){p=null},window.ncaLoadAnalytics=()=>t.head.appendChild(p));var u=e;for(void 0!==a?u=e[a]=[]:a="posthog",u.people=u.people||[],Object.defineProperty(u,"toString",{configurable:!0,enumerable:!0,writable:!0,value:function(t){var e="posthog";return"posthog"!==a&&(e+="."+a),t||(e+=" (stub)"),e}}),Object.defineProperty(u.people,"toString",{configurable:!0,enumerable:!0,writable:!0,value:function(){return u.toString(1)+".people (stub)"}}),o="init capture register register_once register_for_session unregister opt_out_capturing has_opted_out_capturing opt_in_capturing reset isFeatureEnabled getFeatureFlag getFeatureFlagPayload reloadFeatureFlags group identify setPersonProperties setPersonPropertiesForFlags resetPersonPropertiesForFlags setGroupPropertiesForFlags resetGroups onFeatureFlags addFeatureFlagsHandler onSessionId getSurveys getActiveMatchingSurveys renderSurvey canRenderSurvey getNextSurveyStep".split(" "),n=0;n<o.length;n++)g(u,o[n]);e._i.push([i,s,a])},e.__SV=1)}(document,window.posthog||[]);
    // W-01/W3-4: explicit config (no opaque defaults): no autocapture, no
    // pageview, no session recording/surveys. This shell is the ONLY PostHog
    // init on web (Dart captures through ncaCaptureAnalytics below). The
    // opt-out honours the Dart Settings key exactly as shared_preferences
    // stores it on web (flutter. prefix + JSON bool), plus the legacy key.
    window.ncaAnalyticsOptedOut=(()=>{
      try{
        if(localStorage.getItem('nca_analytics_opt_out')==='1')return true;
        const raw=localStorage.getItem('flutter.nca_analytics_opt_out_v1');
        return raw==='true'||JSON.parse(raw||'false')===true;
      }catch(_){return false;}
    })();
    let analyticsInitialised=false;
    function initAnalytics(){
      if(analyticsInitialised||window.ncaAnalyticsOptedOut)return;
      analyticsInitialised=true;
      posthog.init('phc_quTeE4uCQa8G5MtSoVg6tgYjWULipCWMo8R38RsnijL6', {
        api_host: 'https://us.i.posthog.com',
        autocapture: false,
        capture_pageview: false,
        capture_pageleave: false,
        disable_session_recording: true,
        disable_surveys: true,
        person_profiles: 'never'
      });
    }
    initAnalytics();
    // Dart bridge (analytics_bridge_web.dart): capture + live opt-out toggle.
    // W2-20: captures before array.js loads sit in OUR queue, not the
    // PostHog stub queue, so opting out can actually discard them
    // instead of the stub replaying them after the toggle.
    let analyticsQueue=[];
    let analyticsFlushTimer=null;
    function flushAnalyticsQueue(){
      if(window.ncaAnalyticsOptedOut){analyticsQueue=[];return;}
      if(!window.posthog?.__loaded)return;
      const queued=analyticsQueue;analyticsQueue=[];
      for(const [name,properties] of queued){
        try{window.posthog.capture(name,properties);}catch(_){}
      }
    }
    function scheduleAnalyticsFlush(tries=0){
      if(analyticsFlushTimer||!analyticsQueue.length)return;
      analyticsFlushTimer=setTimeout(()=>{
        analyticsFlushTimer=null;
        flushAnalyticsQueue();
        if(analyticsQueue.length&&tries<30)scheduleAnalyticsFlush(tries+1);
        else analyticsQueue=[];
      },1000);
    }
    window.ncaCaptureAnalytics=(name,propertiesJson)=>{
      if(window.ncaAnalyticsOptedOut)return;
      try{
        const properties=JSON.parse(String(propertiesJson||'{}'));
        if(window.posthog?.__loaded){
          window.posthog.capture(String(name),properties);
        }else if(analyticsQueue.length<100){
          analyticsQueue.push([String(name),properties]);
          scheduleAnalyticsFlush();
        }
      }catch(_){}
    };
    window.ncaSetAnalyticsOptOut=(value)=>{
      window.ncaAnalyticsOptedOut=value===true;
      try{
        if(window.ncaAnalyticsOptedOut)localStorage.setItem('nca_analytics_opt_out','1');
        else localStorage.removeItem('nca_analytics_opt_out');
      }catch(_){}
      if(window.ncaAnalyticsOptedOut){
        analyticsQueue=[];
        // Also drop any capture-shaped entries an older shell queued
        // into the stub itself.
        try{
          if(Array.isArray(window.posthog)){
            for(let i=window.posthog.length-1;i>=0;i--){
              if(window.posthog[i]?.[0]==='capture')window.posthog.splice(i,1);
            }
          }
        }catch(_){}
        try{window.posthog?.opt_out_capturing?.();}catch(_){}
      }else{
        initAnalytics();
        try{window.posthog?.opt_in_capturing?.();}catch(_){}
        loadAnalyticsAfterPaint();
      }
    };
    let analyticsScheduled=false;
    function loadAnalyticsAfterPaint(){
      if(analyticsScheduled)return;
      analyticsScheduled=true;
      const load=()=>window.ncaLoadAnalytics?.();
      if('requestIdleCallback' in window)window.requestIdleCallback(load,{timeout:1800});
      else setTimeout(load,200);
    }
    // Load only after a proven first frame; a failed boot must not pay
    // for (or queue events into) the analytics script.
    window.addEventListener('flutter-first-frame',()=>{
      if(!window.ncaAnalyticsOptedOut)loadAnalyticsAfterPaint();
    },{once:true});
  // B27 PWA install + F100 announcement banner + F99 kill-switch (web
  // consumer). All idle-time after first frame; no polling.
  // W-5: the producer is the Worker /app-config (kill_switches +
  // banner from get_app_controls), not status.json, whose producer
  // only ever wrote {ok,updated_at}. Cloudflare first; the relay is
  // a last resort ONLY on the Vercel entry itself (no-VPN users whose
  // Cloudflare hosts are blocked, W-5) and /app-config is CDN-cached
  // at the relay (s-maxage=60), so this adds no per-user invocation
  // beyond the shared cache entry. Pages/CF entries never call it.
  (() => {
    const burmese = window.ncaShellBurmese;
    let deferredInstall = null;
    let firstFrameSeen = false;
    window.addEventListener('flutter-first-frame', () => {
      firstFrameSeen = true;
    }, { once: true });
    window.addEventListener('beforeinstallprompt', event => {
      event.preventDefault();
      deferredInstall = event;
      let dismissed = 0;
      try { dismissed = Number(localStorage.getItem('nca_install_dismissed') || 0); } catch (_) {}
      if (Date.now() - dismissed < 30 * 86400000) return;
      // W-8: one bar only, and a prompt arriving after first frame
      // (the usual engagement timing) shows immediately instead of
      // waiting for a first-frame event that already fired.
      if (document.getElementById('nca-install')) return;
      const bar = document.createElement('div');
      bar.id = 'nca-install';
      const label = document.createElement('span');
      label.textContent = burmese ? 'Home screen မှာ NCA ထည့်ထားမလား?' : 'Add NCA to your home screen?';
      const go = document.createElement('button');
      go.className = 'nca-install-go';
      go.textContent = burmese ? 'ထည့်မယ်' : 'Install';
      const close = document.createElement('button');
      close.className = 'nca-install-x';
      close.textContent = '✕';
      close.setAttribute('aria-label', 'Dismiss');
      const dismiss = () => {
        try { localStorage.setItem('nca_install_dismissed', String(Date.now())); } catch (_) {}
        bar.remove();
      };
      go.addEventListener('click', async () => {
        bar.remove();
        try { await deferredInstall.prompt(); } catch (_) {}
        deferredInstall = null;
      });
      close.addEventListener('click', dismiss);
      bar.append(label, go, close);
      if (firstFrameSeen) document.body.appendChild(bar);
      else window.addEventListener('flutter-first-frame',
        () => { if (!document.getElementById('nca-install')) document.body.appendChild(bar); },
        { once: true });
    });
    window.addEventListener('appinstalled', () => {
      document.getElementById('nca-install')?.remove();
    });
    window.ncaDisabledSourcesJson = () =>
      JSON.stringify(window.ncaDisabledSources || []);
    window.ncaOnDisabledSources = (cb) => {
      (window.ncaDisabledSourcesCallbacks ||= []).push(cb);
    };
    const loadStatus = async () => {
      // Hosts only; one shared scheme prefix builds every origin.
      // The Vercel relay host joins only on a *.vercel.app entry (W-5).
      const origins = [
        'football-api.nyeinchanaung.us.ci',
        'football-api.nyeinchanaung.ccwu.cc',
        ...((window.location?.hostname || '').endsWith('.vercel.app')
          ? ['nca25-live-relay.vercel.app'] : []),
      ].map(host => 'https://' + host);
      let status = null;
      for (const origin of origins) {
        try {
          const controller = new AbortController();
          const timer = setTimeout(() => controller.abort(), 4000);
          try {
            const response = await fetch(origin + '/app-config',
              { credentials: 'omit', signal: controller.signal });
            if (!response.ok) continue;
            status = await response.json();
          } finally { clearTimeout(timer); }
          if (status) break;
        } catch (_) {}
      }
      if (!status) return;
      try {
        const switches = status.kill_switches || {};
        const disabled = Object.keys(switches)
          .filter(name => switches[name]?.disabled === true).slice(0, 32);
        window.ncaDisabledSources = disabled;
        window.dispatchEvent(new CustomEvent('nca-disabled-sources',
          { detail: disabled }));
        for (const cb of (window.ncaDisabledSourcesCallbacks || [])) {
          try { cb(JSON.stringify(disabled)); } catch (_) {}
        }
        const note = status.banner;
        const text = String((burmese ? note?.message_my : note?.message_en) ||
          note?.message_my || note?.message_en || '').trim().slice(0, 300);
        if (!note?.id || !text) return;
        if (note.ends_at && Date.parse(note.ends_at) < Date.now()) return;
        if (document.getElementById('nca-banner')) return;
        let seen = '';
        try { seen = localStorage.getItem('nca_banner_seen') || ''; } catch (_) {}
        if (note.dismissible !== false && seen === String(note.id)) return;
        const bar = document.createElement('div');
        bar.id = 'nca-banner';
        bar.setAttribute('role', 'status');
        const label = document.createElement('span');
        label.textContent = text;
        bar.appendChild(label);
        if (note.dismissible !== false) {
          const close = document.createElement('button');
          close.textContent = burmese ? 'ပိတ်မယ်' : 'Dismiss';
          close.addEventListener('click', () => {
            try { localStorage.setItem('nca_banner_seen', String(note.id)); } catch (_) {}
            bar.remove();
          });
          bar.appendChild(close);
        }
        document.body.appendChild(bar);
      } catch (_) {}
    };
    window.addEventListener('flutter-first-frame', () => {
      if ('requestIdleCallback' in window) {
        window.requestIdleCallback(loadStatus, { timeout: 3000 });
      } else setTimeout(loadStatus, 500);
    }, { once: true });
  })();
  // Voice search (web/iOS Safari/PWA): webkitSpeechRecognition with
  // feature detection. Dart (voice_recognizer_bridge_web.dart) calls
  // ncaVoiceSearch(locale) and gets a JSON string back:
  //   {"alternatives":[...]} or {"error":"unsupported"|"insecure"|
  //   "not-allowed"|"no-speech"|...}
  // Mic permission is requested by recognition.start() itself; a
  // denied prompt surfaces as not-allowed and Dart falls back to text
  // search. No audio leaves the browser except to the browser vendor's
  // own recognition service, same as any web speech input.
  (() => {
    const Recognition =
      window.SpeechRecognition || window.webkitSpeechRecognition;
    window.ncaVoiceSearchSupported = () =>
      Boolean(Recognition) && window.isSecureContext === true;
    let active = null;
    window.ncaVoiceSearch = (locale) => new Promise((resolve) => {
      if (!Recognition) {
        resolve(JSON.stringify({ error: 'unsupported' }));
        return;
      }
      if (window.isSecureContext !== true) {
        resolve(JSON.stringify({ error: 'insecure' }));
        return;
      }
      // W2-19: a second call settles the first promise as aborted and
      // only ever clears its OWN active slot, so the first session's
      // late onend cannot orphan the second.
      if (active) {
        const previous = active;
        active = null;
        try { previous.recognition.abort(); } catch (_) {}
        previous.settle({ error: 'aborted' });
      }
      let settled = false;
      let recognition;
      const done = (payload) => {
        if (settled) return;
        settled = true;
        if (active && active.recognition === recognition) active = null;
        resolve(JSON.stringify(payload));
      };
      try {
        recognition = new Recognition();
      } catch (_) {
        done({ error: 'unsupported' });
        return;
      }
      active = { recognition, settle: done };
      recognition.lang = String(locale || 'en-US');
      recognition.interimResults = false;
      recognition.continuous = false;
      // Alternatives matter: the right team/channel name is often not
      // the top hypothesis, and Dart fuzzy-matches all of them.
      recognition.maxAlternatives = 5;
      const timer = setTimeout(() => {
        try { recognition.abort(); } catch (_) {}
        done({ error: 'no-speech' });
      }, 15000);
      recognition.onresult = (event) => {
        clearTimeout(timer);
        const alternatives = [];
        try {
          const result = event.results && event.results[0];
          if (result) {
            for (let i = 0; i < result.length; i++) {
              const text = String(result[i]?.transcript || '').trim();
              if (text && !alternatives.includes(text)) {
                alternatives.push(text);
              }
            }
          }
        } catch (_) {}
        done(alternatives.length
          ? { alternatives }
          : { error: 'no-speech' });
      };
      recognition.onerror = (event) => {
        clearTimeout(timer);
        done({ error: String(event?.error || 'unavailable') });
      };
      recognition.onend = () => {
        clearTimeout(timer);
        done({ error: 'no-speech' });
      };
      try {
        recognition.start();
      } catch (_) {
        clearTimeout(timer);
        done({ error: 'unavailable' });
      }
    });
  })();
