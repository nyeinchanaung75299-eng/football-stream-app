import 'dart:convert';

import '../network_endpoints.dart';

List<String> channelPreviewRoutes(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.userInfo.isNotEmpty ||
      uri.port != 443 ||
      !uri.path.startsWith('/p/') ||
      !{
        cloudflarePublicBase,
        cloudflarePublicBaseAlt,
        vercelBackupBase,
      }.contains(uri.origin)) {
    return [url];
  }
  // A-45: Admin test playback never rides free-plan Vercel bandwidth.
  final hosts = [cloudflarePublicBase, cloudflarePublicBaseAlt];
  return [
    for (final base in hosts)
      uri.replace(host: Uri.parse(base).host).toString(),
  ];
}

/// W3-17/C4: on Admin Web the ClearKey pair is NOT embedded in the
/// frame document at all - the document is generic, loaded from a Blob
/// URL, and the config arrives by postMessage after a nonce-checked
/// ready handshake. Native keeps the embedded config because
/// InAppWebView initialData has no parent frame to message from; the
/// pair comes from the admin-authenticated channel line either way
/// (there is no license URL for a manually configured line). The frame
/// keeps allow-same-origin because browser EME requires a real origin.
Map<String, dynamic> channelPlaybackConfig(
        Map<String, dynamic> line, String nonce) =>
    {
      'routes': channelPreviewRoutes(line['stream_url']?.toString() ?? ''),
      'type': line['stream_type'],
      'keyId': line['key_id'],
      'keyData': line['key_data'],
      'nonce': nonce,
    };

String channelPlaybackDocument(Map<String, dynamic> line, String nonce,
    {bool embedConfig = true}) {
  final config = embedConfig
      ? jsonEncode(channelPlaybackConfig(line, nonce))
          .replaceAll('&', r'\u0026')
          .replaceAll('<', r'\u003c')
          .replaceAll('>', r'\u003e')
          .replaceAll('\u2028', r'\u2028')
          .replaceAll('\u2029', r'\u2029')
      : 'null';
  return '''<!doctype html><html><meta name="viewport" content="width=device-width,initial-scale=1"><style>
  body{margin:0;background:#07100c;color:#e2f6e8;font:15px system-ui}video{width:100%;max-height:70vh;background:#000}button{padding:14px;margin:12px;border:0;border-radius:12px;background:#a5d7a7;font-size:16px}p{padding:0 12px}</style>
  <video id="v" playsinline muted controls></video><button id="start">Start video test</button><p id="state">This test verifies decoded video frames on this device.</p>
  <script>
  // W3-17: prefer the vendored Shaka the viewer build already ships
  // (../vendor/ from /admin/, vendor/ standalone); the Google CDN copy is
  // only a last resort and is SRI-pinned to the vendored bytes. This also
  // keeps the test working when Google is unreachable.
  window.__ncaShakaReady=(async()=>{
    const sources=[
      {src:'../vendor/shaka-player.compiled.js?v=5.2.12'},
      {src:'vendor/shaka-player.compiled.js?v=5.2.12'},
      {src:'https://ajax.googleapis.com/ajax/libs/shaka-player/5.2.12/shaka-player.compiled.js',
       integrity:'sha256-si39umMRBMSKZUy2I7CLD3ni1SyDwOm0t8/1RzC1WJQ='}];
    for(const source of sources){
      if(window.shaka)return true;
      const loaded=await new Promise(resolve=>{
        const script=document.createElement('script');
        script.src=source.src;
        if(source.integrity){script.integrity=source.integrity;script.crossOrigin='anonymous';}
        script.onload=()=>resolve(Boolean(window.shaka));
        script.onerror=()=>resolve(false);
        document.head.appendChild(script);
      });
      if(loaded)return true;
    }
    return Boolean(window.shaka);
  })();
  </script>
  <script>
  let c=$config;const v=document.getElementById('v'),s=document.getElementById('state');let done=false,frames=0,startTime=0,player,timer,attempt=0;
  if(!c){document.getElementById('start').disabled=true;
   addEventListener('message',event=>{
     if(event.source!==parent||event.origin!==location.origin)return;
     const data=event.data;
     if(data&&data.type==='nca-probe-config'&&data.config&&data.config.nonce){
       c=data.config;document.getElementById('start').disabled=false;
     }
   });
   parent.postMessage({type:'nca-probe-ready'},location.origin);
  }
  async function recover(id,status){
    if(done||id!==attempt)return;
    if(status!=='failed'||id>=c.routes.length){finish(status);return;}
    attempt++;clearTimeout(timer);v.onerror=null;
    const previous=player;player=null;
    try{await previous?.destroy();}catch(_){}
    v.pause();v.removeAttribute('src');v.load();
    start(attempt);
  }
  function finish(status){if(done)return;done=true;clearTimeout(timer);v.onerror=null;v.pause();const q=v.getVideoPlaybackQuality?.();
   const r={nonce:c.nonce,status,frames:Math.max(frames,q?.totalVideoFrames||0),width:v.videoWidth,height:v.videoHeight,advanced:v.currentTime-startTime};
   s.textContent=status==='verified'?'Video frames decoded successfully.':status==='unsupported'?'This device does not support this playback configuration.':'Video did not start on this device.';
   if(window.flutter_inappwebview)window.flutter_inappwebview.callHandler('ncaProbe',r);else parent.postMessage(r,location.origin);player?.destroy();}
  function frame(){frames++;if(!done)v.requestVideoFrameCallback?.(frame);}
  document.getElementById('start').onclick=async()=>{document.getElementById('start').disabled=true;s.textContent='Checking video…';
   v.muted=true;v.requestVideoFrameCallback?.(frame);start(++attempt);
  };
  async function start(id){
   const url=c.routes[id-1];
   timer=setTimeout(()=>recover(id,'failed'),id<c.routes.length?10000:25000);
   startTime=v.currentTime;
   try{
    if(c.type==='flv'){finish('unsupported');return;}
    if(c.type==='dash'||c.keyId||!v.canPlayType('application/vnd.apple.mpegurl')){
     await window.__ncaShakaReady;
     if(id!==attempt||done)return;
     if(!window.shaka){finish('unsupported');return;}shaka.polyfill.installAll();
     if(!shaka.Player.isBrowserSupported()){finish('unsupported');return;}
     player=new shaka.Player();await player.attach(v);if(id!==attempt||done)return;
     if(c.keyId&&c.keyData){const keys={};keys[c.keyId]=c.keyData;player.configure({drm:{clearKeys:keys}});}
     player.addEventListener('error',e=>recover(id,[6001,6002].includes(e.detail?.code)?'unsupported':'failed'));
     await player.load(url,null,c.type==='dash'?'application/dash+xml':c.type==='hls'?'application/x-mpegurl':c.type==='mp4'?'video/mp4':undefined);
    }else {v.onerror=()=>recover(id,'failed');v.src=url;}
    if(id!==attempt||done)return;
    await v.play();
    const interval=setInterval(()=>{if(done||id!==attempt){clearInterval(interval);return;}const q=v.getVideoPlaybackQuality?.();
     if(Math.max(frames,q?.totalVideoFrames||0)>=10&&v.videoWidth>0&&v.videoHeight>0&&v.currentTime-startTime>0.2)finish('verified');},200);
   }catch(e){recover(id,[6001,6002].includes(e.code)?'unsupported':'failed');}
  };
  </script></html>''';
}
