import assert from 'node:assert/strict';
import test from 'node:test';
import { GET as proxy } from './api/proxy.js';
import { GET as logo } from './api/channel-logo.js';

const origin = 'https://backup.example';

test('team logos use the cached Worker image without forwarding caller credentials', async () => {
  await withFetch(async (url, init) => {
    assert.equal(String(url), 'https://football-api.nyeinchanaung.us.ci/team-logos/2964');
    assert.equal(init.headers.Authorization, undefined);
    assert.equal(init.redirect, 'error');
    return new Response(Buffer.from('89504e470d0a1a0a', 'hex'), {headers:{'Content-Type':'image/png'}});
  }, async () => {
    const response=await logo(new Request(origin+'/api/channel-logo?team=2964&url=https://other.example', {headers:{Authorization:'Bearer fixture'}}));
    assert.equal(response.status,200);
    assert.equal(response.headers.get('Content-Type'),'image/png');
    assert.equal(response.headers.get('Access-Control-Allow-Origin'),'*');
    assert.equal((await response.arrayBuffer()).byteLength,8);
  });
});

test('team logos reject arbitrary identifiers and non-image upstream content', async () => {
  let calls=0;
  await withFetch(async()=>{calls++;return new Response('<html>unavailable</html>');}, async()=>{
    assert.equal((await logo(new Request(origin+'/api/channel-logo?team=https://other.example'))).status,404);
    assert.equal(calls,0);
    assert.equal((await logo(new Request(origin+'/api/channel-logo?team=2964'))).status,502);
    assert.equal(calls,1);
  });
});

test('Live 2 GET and POST routes replace Totalsportek without opening arbitrary providers', async () => {
  const calls=[];
  await withFetch(async (url,init) => {
    calls.push({path:new URL(url).pathname,method:init.method});
    return Response.json({ok:true,streams:[]});
  }, async () => {
    for (const [action,method] of [['matches','GET'],['streams','POST']]) {
      const response=await proxy(new Request(origin+'/sources/repository/'+action,
        method==='POST'?{method,body:'{}'}:{}));
      assert.equal(response.status,200);await response.body.cancel();
    }
    assert.equal((await proxy(new Request(origin+'/sources/unapproved-provider/matches'))).status,404);
    assert.equal((await proxy(new Request(origin+'/sources/totalsportek/matches'))).status,404);
  });
  assert.deepEqual(calls,[{path:'/sources/repository/matches',method:'GET'},
    {path:'/sources/repository/streams',method:'POST'}]);
});
const backend = 'https://woggzixprvyjnfjzsglz.supabase.co';
test('Arena Koora match and stream requests retain the VPN-free public route', async () => {
  const calls=[];
  await withFetch(async (url,init)=>{
    calls.push({path:new URL(url).pathname,method:init.method});
    return Response.json({ok:true,streams:[]});
  },async()=>{
    for(const [action,method] of [['matches','GET'],['streams','POST']]) {
      const response=await proxy(new Request(origin+'/sources/arena/'+action,
        method==='POST'?{method,body:'{}'}:{}));
      assert.equal(response.status,200);await response.body.cancel();
    }
  });
  assert.deepEqual(calls,[{path:'/sources/arena/matches',method:'GET'},
    {path:'/sources/arena/streams',method:'POST'}]);
});
const worker = 'https://football-api.nyeinchanaung.us.ci';

test('private channel-source-sync uses the authenticated Admin gateway',async()=>{
 let called=false;
 await withFetch(async(url,init)=>{
  called=true;assert.equal(String(url),worker+'/admin/functions/channel-source-sync');
  assert.equal(init.headers.get('Authorization'),'Bearer operator-fixture');return Response.json({ok:true});
 },async()=>{
  const path=origin+'/admin/functions/channel-source-sync';
  assert.equal((await proxy(new Request(path,{method:'POST',body:'{}'}))).status,401);
  const result=await proxy(new Request(path,{method:'POST',headers:{Authorization:'Bearer operator-fixture'},body:'{}'}));
  assert.equal(result.status,200);await result.body.cancel();assert(called);
 });
});

async function withFetch(stub, action) {
  const previous = globalThis.fetch;
  globalThis.fetch = stub;
  try { return await action(); } finally { globalThis.fetch = previous; }
}

test('Admin health checks real Supabase Auth with a caller-supplied public key', async () => {
  await withFetch(async (url, init) => {
    assert.equal(String(url), backend + '/auth/v1/health');
    assert.equal(init.headers.get('apikey'), 'test-public-key');
    return Response.json({name: 'GoTrue'});
  }, async () => {
    const response = await proxy(new Request(origin + '/backend-health', {
      headers: {'apikey': 'test-public-key'},
    }));
    assert.equal(response.status, 200);
    assert.equal((await response.json()).name, 'GoTrue');
  });
});

test('Auth credentials, user JWTs, REST writes and count headers pass through unchanged', async () => {
  const seen = [];
  await withFetch(async (url, init) => {
    seen.push({ url: String(url), method: init.method, headers: init.headers,
      body: init.body ? await new Response(init.body).text() : null });
    if (String(url).includes('/auth/')) return Response.json({ access_token: 'test-user-jwt' });
    return new Response('[]', { status: 200, headers: { 'Content-Type': 'application/json', 'Content-Range': '0-0/12' } });
  }, async () => {
    const loginBody = JSON.stringify({ email: 'test@example.invalid', password: 'fixture-password' });
    const login = await proxy(new Request(origin + '/api/proxy?route=auth/v1/token&grant_type=password', {
      method: 'POST', headers: { apikey: 'test-publishable-key', 'Content-Type': 'application/json', Cookie: 'private-cookie' }, body: loginBody,
    }));
    assert.equal((await login.json()).access_token, 'test-user-jwt');
    assert.equal(seen[0].url, backend + '/auth/v1/token?grant_type=password');
    assert.equal(seen[0].body, loginBody);
    assert.equal(seen[0].headers.get('apikey'), 'test-publishable-key');
    assert.equal(seen[0].headers.has('Cookie'), false);

    const write = await proxy(new Request(origin + '/api/proxy?route=rest/v1/matches&ncaPath=matches&id=eq.test&path=eq.fixture', {
      method: 'PATCH', headers: { Authorization: 'Bearer test-user-jwt', apikey: 'test-publishable-key', Prefer: 'return=representation', 'Content-Type': 'application/json' },
      body: '{"is_featured":true}',
    }));
    assert.equal(seen[1].method, 'PATCH');
    assert.equal(seen[1].url, backend + '/rest/v1/matches?id=eq.test&path=eq.fixture');
    assert.equal(seen[1].headers.get('Authorization'), 'Bearer test-user-jwt');
    assert.equal(seen[1].headers.get('Prefer'), 'return=representation');
    assert.equal(write.headers.get('Content-Range'), '0-0/12');
    assert.equal(write.headers.get('Cache-Control'), 'no-store');
    assert.match(write.headers.get('Access-Control-Expose-Headers'), /Content-Range/);
    await write.body.cancel();
  });
});

test('Admin authorization stays with the original Worker and unsupported proxy targets are rejected', async () => {
  let requests = 0;
  await withFetch(async (url, init) => {
    requests += 1;
    assert.equal(String(url), worker + '/admin/functions/football-fixtures');
    assert.equal(init.headers.get('Authorization'), 'Bearer non-admin-fixture');
    return Response.json({ error: 'Admin access required.' }, { status: 403 });
  }, async () => {
    const unauthenticated = await proxy(new Request(origin + '/admin/functions/football-fixtures', { method: 'POST', body: '{}' }));
    assert.equal(unauthenticated.status, 401);
    assert.equal(requests, 0);
    const unauthorized = await proxy(new Request(origin + '/admin/functions/football-fixtures', {
      method: 'POST', headers: { Authorization: 'Bearer non-admin-fixture' }, body: '{}',
    }));
    assert.equal(unauthorized.status, 403);
    await unauthorized.body.cancel();
    for (const path of ['/api/proxy?route=https://evil.invalid/', '/api/proxy?route=p/token/../../auth/v1/token', '/api/proxy?route=rest/v1/matches&route=p/token', '/functions/v1/unlisted-function']) {
      const response = await proxy(new Request(origin + path));
      assert.ok([400, 404].includes(response.status), path);
    }
    assert.equal(requests, 1);
  });
});

test('TV schedule metadata forwards through Vercel without requiring VPN access to the client Worker', async () => {
  const today = new Date().toISOString().slice(0, 10);
  await withFetch(async (url, init) => {
    assert.equal(String(url), worker + '/tv-schedule'); // defaults stripped
    assert.equal(init.method, 'GET');
    assert.equal(init.headers.has('Authorization'), false);
    return Response.json({ channels: [], channel_count: 0 });
  }, async () => {
    const response = await proxy(new Request(origin +
      '/tv-schedule?date=' + today + '&days=8'));
    assert.equal(response.status, 200);
    assert.deepEqual(await response.json(), { channels: [], channel_count: 0 });
  });
});

test('Channel routes forward to the protected Worker', async () => {
  const seen = [];
  await withFetch(async (url, init) => {
    seen.push({url: String(url), method: init.method});
    return Response.json({ok: true});
  }, async () => {
    const catalog = await proxy(new Request(origin + '/api/proxy?route=channels'));
    assert.equal(catalog.status, 200);
    const streams = await proxy(new Request(origin +
      '/api/proxy?route=channels/12345678-1234-1234-1234-123456789012/streams'));
    assert.equal(streams.status, 200);
    assert.equal(seen[0].url, worker + '/channels');
    assert.equal(seen[1].method, 'GET');
  });
});

test('Protected match metadata keeps the Worker playback origin; legacy Vercel range fallback remains intact', async () => {
  await withFetch(async (url, init) => {
    assert.equal(init.headers.has('Authorization'), false);
    assert.equal(init.headers.has('apikey'), false);
    if (String(url).includes('/matches/')) return Response.json({
      ok: true, streams: [{ stream_url: worker + '/p/test-token/manifest.mpd' }],
    });
    assert.equal(init.headers.get('Range'), 'bytes=0-3');
    return new Response(Uint8Array.from([0, 255, 1, 128]), { status: 206, headers: { 'Content-Type': 'video/mp4', 'Content-Range': 'bytes 0-3/100', 'Accept-Ranges': 'bytes' } });
  }, async () => {
    const lines = await proxy(new Request(origin + '/matches/test/streams', { headers: { Authorization: 'Bearer private-fixture', apikey: 'private-fixture' } }));
    const streamUrl = (await lines.json()).streams[0].stream_url;
    assert.equal(streamUrl, worker + '/p/test-token/manifest.mpd');
    assert.ok(!streamUrl.startsWith(origin + '/p/'), 'Video must not loop through Vercel');
    const data = await proxy(new Request(origin + '/p/test-token/segment.mp4', { headers: { Range: 'bytes=0-3' } }));
    assert.equal(data.status, 206);
    assert.equal(data.headers.get('Content-Range'), 'bytes 0-3/100');
    assert.deepEqual(new Uint8Array(await data.arrayBuffer()), Uint8Array.from([0, 255, 1, 128]));
  });
});

test('Channel and source metadata preserve canonical protected Worker URLs', async () => {
  const channel = '12345678-1234-1234-1234-123456789012';
  await withFetch(async (url) => {
    assert.equal(new URL(String(url)).origin, worker);
    return Response.json({
      ok: true, streams: [{ stream_url: worker + '/p/signed-session' }],
    });
  }, async () => {
    for (const path of [
      '/channels/' + channel + '/streams',
      '/sources/soco/streams',
    ]) {
      const isSource = path.startsWith('/sources/');
      const response = await proxy(new Request(origin + path, isSource
        ? { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: '{}' }
        : {}));
      assert.equal(response.status, 200);
      assert.equal((await response.json()).streams[0].stream_url, worker + '/p/signed-session');
    }
  });
});

test('Explicit Vercel HLS and DASH fallbacks keep segment URLs on Vercel', async () => {
  const url = worker + '/p/session/segment-00001.m4s';
  for (const [type, body] of [
    ['application/dash+xml', '<MPD><BaseURL>' + url + '</BaseURL></MPD>'],
    ['application/vnd.apple.mpegurl', '#EXTM3U\\n' + url + '\\n'],
  ]) {
    await withFetch(async () => new Response(body, { headers: { 'Content-Type': type } }), async () => {
      const response = await proxy(new Request(origin + '/p/session/playlist'));
      assert.equal(response.status, 200);
      const content = await response.text();
      assert.ok(!content.includes(url));
      assert.ok(content.includes(origin + '/p/session/segment-00001.m4s'));
    });
  }
});

test('Metadata HEAD works with a GET-only upstream and has no response body', async () => {
  const methods = [];
  await withFetch(async (_, init) => {
    methods.push(init.method);
    // W-32: HEAD is forwarded as HEAD first; a GET-only upstream 405s
    // and the relay retries once as GET, cancelling the body.
    if (init.method === 'HEAD') return new Response(null, { status: 405 });
    return Response.json({ ok: true });
  }, async () => {
    const response = await proxy(new Request(origin + '/health', { method: 'HEAD' }));
    assert.deepEqual(methods, ['HEAD', 'GET']);
    assert.equal(response.status, 200);
    assert.equal(await response.text(), '');
  });
});

test('The header timeout does not cut a healthy continuous media stream after 20 seconds', async (t) => {
  t.mock.timers.enable({ apis: ['setTimeout'] });
  let signal;
  let stream;
  await withFetch(async (_, init) => {
    signal = init.signal;
    return new Response(new ReadableStream({ start(controller) { stream = controller; } }), { headers: { 'Content-Type': 'video/x-flv' } });
  }, async () => {
    const response = await proxy(new Request(origin + '/p/test-token/video.flv'));
    // W3-14: a healthy stream keeps making progress, which re-arms the
    // 30s idle bound; only a stalled/slow-trickle body is cut.
    t.mock.timers.tick(25000);
    assert.equal(signal.aborted, false);
    const reading = response.arrayBuffer();
    stream.enqueue(Uint8Array.from([70, 76, 86]));
    await Promise.resolve();
    t.mock.timers.tick(25000);
    assert.equal(signal.aborted, false);
    stream.close();
    assert.deepEqual(new Uint8Array(await reading), Uint8Array.from([70, 76, 86]));
  });
});

test('Password sign-in accepts a healthy Supabase response after 20 seconds', async (t) => {
  t.mock.timers.enable({ apis: ['setTimeout'] });
  await withFetch(async (_, { signal }) => {
    await new Promise((resolve, reject) => {
      setTimeout(resolve, 24500);
      signal.addEventListener('abort', () => reject(signal.reason), { once: true });
    });
    return Response.json({ fixture: 'completed' });
  }, async () => {
    const pending = proxy(new Request(origin + '/auth/v1/token?grant_type=password', {
      method: 'POST',
      body: '{}',
    }));
    await new Promise(resolve => setImmediate(resolve));
    t.mock.timers.tick(24500);
    const response = await pending;
    assert.equal(response.status, 200);
    assert.equal((await response.json()).fixture, 'completed');
  });
});

test('Metadata body stalls time out and public service probes cannot claim an OAuth connection', async (t) => {
  t.mock.timers.enable({ apis: ['setTimeout'] });
  const logged = [];
  t.mock.method(console, 'error', (...args) => logged.push(args));
  await withFetch(async (_, init) => new Response(new ReadableStream({
    start(controller) { init.signal.addEventListener('abort', () => controller.error(new DOMException('fixture-token', 'AbortError'))); },
  }), { headers: { 'Content-Type': 'application/json' } }), async () => {
    const pending = proxy(new Request(origin + '/matches'));
    await new Promise(resolve => setImmediate(resolve));
    // W3-15: headers return immediately (no first-chunk await); a stalled
    // body then fails the stream on the idle timeout instead of a 504.
    const response = await pending;
    assert.equal(response.status, 200);
    const reading = response.text();
    const rejection = assert.rejects(reading);
    t.mock.timers.tick(30000);
    await rejection;
    assert.equal(JSON.stringify(logged).includes('fixture-token'), false);
  });
  const targets = [];
  await withFetch(async (url) => {
    targets.push(String(url));
    return new Response(null, { status: String(url).includes('googleapis') ? 401 : 200 });
  }, async () => {
    const response = await proxy(new Request(origin + '/service-health'));
    const result = await response.json();
    assert.equal(result.scope, 'service-reachability-via-vercel');
    // W-33: irrelevant PostHog/Google Drive probes are gone.
    assert.equal(result.results.some(row => row.service === 'google-drive'), false);
    assert.equal(targets.length, 3);
    assert.equal(JSON.stringify(result).includes('connected'), false);
  });
});

test('Browser Run scanner proxy preserves Admin authentication',async()=>{
  const calls=[];
  await withFetch(async(url,init)=>{
    calls.push({url:String(url),auth:init.headers.get('Authorization')});
    return Response.json({error:'Browser disabled'}, {status:503});
  },async()=>{
    const unauth=await proxy(new Request(origin+'/admin/stream-detect-browser',{
      method:'POST',body:'{}',
    }));
    assert.equal(unauth.status,401);
    const result=await proxy(new Request(origin+'/admin/stream-detect-browser',{
      method:'POST',headers:{Authorization:'Bearer test-authenticated-admin'},
      body:JSON.stringify({url:'https://video.example.org/watch',authorized:true}),
    }));
    assert.equal(result.status,503);
    assert.deepEqual(calls,[{
      url:worker+'/admin/stream-detect-browser',
      auth:'Bearer test-authenticated-admin',
    }]);
  });
});


test('removed source aliases cannot reach a provider through the public proxy', async () => {
  const seen=[];
  await withFetch(async(url,init)=>{seen.push(String(url));return Response.json({ok:true,matches:[]});}, async()=>{
    for(const source of ['xoilac','camel']){
      const response=await proxy(new Request(origin+'/sources/'+source+'/matches'));
      assert.equal(response.status,404);
    }
  });
  assert.equal(seen.length,0);
});


test('Telegram connector forwards only an Admin bearer session to the trusted Supabase Edge Function', async () => {
  const calls = [];
  await withFetch(async (url, init) => {
    calls.push({url:String(url),auth:init.headers.get('Authorization'),apiKey:init.headers.get('apikey')});
    return Response.json({error:'Admin role required'}, {status:403});
  }, async () => {
    const result = await proxy(new Request(origin + '/functions/v1/telegram-connect', {
      method:'POST',
      headers: {
        Authorization:'Bearer admin-session-fixture',
        apikey:'public-key-fixture',
        'Content-Type':'application/json',
      }, body:'{}',
    }));
    assert.equal(result.status,403);
    await result.body.cancel();
  });
  assert.deepEqual(calls,[{
    url: backend + '/functions/v1/telegram-connect',
    auth:'Bearer admin-session-fixture',apiKey:'public-key-fixture',
  }]);
  await withFetch(async () => { throw new Error('Unexpected upstream fetch'); }, async () => {
    const response=await proxy(new Request(origin + '/functions/v1/unapproved-telegram-function', {
      method:'POST',body:'{}',
    }));
    assert.equal(response.status,404);
  });
});

test('the relay uses its server identity instead of forwarding a rejected client fingerprint',async()=>{
 await withFetch(async(url,init)=>{
  assert.equal(init.headers.get('User-Agent'),'NCA-Relay/1.0');
  return Response.json({ok:true});
 },async()=>{
  const r=await proxy(new Request(origin+'/health',{headers:{'User-Agent':'Python-urllib/3.12'}}));
  assert.equal(r.status,200);await r.body.cancel();
 });
});

test('admin surface is per-IP capped at the relay (Backend-18)',async()=>{
 let calls=0;
 await withFetch(async()=>{calls++;return Response.json({ok:true});},async()=>{
  let last;
  for(let i=0;i<125;i++){
   last=await proxy(new Request(origin+'/admin/functions/football-fixtures',{
    method:'POST',body:'{}',
    headers:{Authorization:'Bearer fixture','x-real-ip':'198.51.100.77'},
   }));
   await last.body.cancel();
   if(i<120)assert.equal(last.status,200,`request ${i}`);
  }
  assert.equal(last.status,429);
  assert.equal(calls,120);
 });
});

test('ClearKey license POST passes through the relay; other public POSTs stay blocked', async () => {
  const calls = [];
  await withFetch(async (url, init) => {
    calls.push({ path: new URL(url).pathname, method: init.method,
      body: init.body ? await new Response(init.body).text() : null });
    return Response.json({ keys: [{ kty: 'oct', kid: 'fixture', k: 'fixture' }] });
  }, async () => {
    const license = await proxy(new Request(origin + '/p/test-token/clearkey', {
      method: 'POST', headers: { 'Content-Type': 'application/json' },
      body: '{"kids":["fixture"],"type":"temporary"}',
    }));
    assert.equal(license.status, 200);
    await license.body.cancel();
    const getLicense = await proxy(new Request(origin + '/p/test-token/clearkey'));
    assert.equal(getLicense.status, 200);
    await getLicense.body.cancel();
    for (const path of ['/p/test-token/manifest.mpd', '/p/test-token/clearkey/extra',
        '/p/test-token', '/matches', '/channels']) {
      const blocked = await proxy(new Request(origin + path, { method: 'POST', body: '{}' }));
      assert.equal(blocked.status, 405, path);
    }
    const put = await proxy(new Request(origin + '/p/test-token/clearkey', { method: 'PUT', body: '{}' }));
    assert.equal(put.status, 405);
  });
  assert.deepEqual(calls, [
    { path: '/p/test-token/clearkey', method: 'POST', body: '{"kids":["fixture"],"type":"temporary"}' },
    { path: '/p/test-token/clearkey', method: 'GET', body: null },
  ]);
});

test('W-26/W-28 credentialed CORS covers web entries and caches preflight', async () => {
  for (const webOrigin of ['https://nca25-web.vercel.app', 'https://nca.nyeinchanaung.us.ci']) {
    const preflight = await proxy(new Request(origin + '/auth/v1/token', {
      method: 'OPTIONS', headers: { Origin: webOrigin },
    }));
    assert.equal(preflight.status, 204);
    assert.equal(preflight.headers.get('Access-Control-Allow-Origin'), webOrigin);
    assert.equal(preflight.headers.get('Access-Control-Max-Age'), '86400');
  }
  const blocked = await proxy(new Request(origin + '/auth/v1/token', {
    method: 'OPTIONS', headers: { Origin: 'https://evil.example' },
  }));
  assert.equal(blocked.headers.get('Access-Control-Allow-Origin'), null);
});

test('W-29 public metadata strips cache-busting query and sends SWR', async () => {
  await withFetch(async (url) => {
    assert.equal(String(url), worker + '/matches');
    return Response.json({ ok: true });
  }, async () => {
    const response = await proxy(new Request(origin + '/matches?x=random&cb=123'));
    assert.equal(response.status, 200);
    assert.match(response.headers.get('Cache-Control'), /stale-while-revalidate=60/);
    assert.match(response.headers.get('Vercel-CDN-Cache-Control'), /s-maxage=15/);
    await response.text();
  });
});

test('W-31 chunked request body over cap is rejected by byte count', async () => {
  let called = false;
  await withFetch(async () => { called = true; return Response.json({}); }, async () => {
    const response = await proxy(new Request(origin + '/sources/soco/streams', {
      method: 'POST', body: 'x'.repeat(70 * 1024),
      headers: { 'Content-Type': 'application/json' },
    }));
    assert.equal(response.status, 413);
    assert.equal(called, false);
  });
});

test('W-35 manifest children on either Cloudflare origin stay on the relay', async () => {
  await withFetch(async () => new Response(
    '#EXTM3U\nhttps://football-api.nyeinchanaung.ccwu.cc/p/tok/seg1.ts\n' +
    'https:\\/\\/football-api.nyeinchanaung.us.ci\\/p\\/tok\\/seg2.ts\n',
    { headers: { 'Content-Type': 'application/vnd.apple.mpegurl' } }), async () => {
    const response = await proxy(new Request(origin + '/p/tok/index.m3u8'));
    const text = await response.text();
    assert.ok(text.includes(origin + '/p/tok/seg1.ts'));
    assert.ok(!text.includes('ccwu.cc'));
    assert.ok(!text.includes('us.ci'));
  });
});

test('W-36 channel logo HEAD/OPTIONS and negative cache', async () => {
  const { HEAD: logoHead, OPTIONS: logoOptions } = await import('./api/channel-logo.js');
  assert.equal((await logoOptions()).status, 204);
  const missing = await logoHead(new Request(origin + '/api/channel-logo?id=bad'));
  assert.equal(missing.status, 404);
  assert.match(missing.headers.get('Vercel-CDN-Cache-Control'), /s-maxage=300/);
});

test('W3-2 middleware canonicalises junk-query public GETs at the edge', async () => {
  const { default: middleware } = await import('./middleware.js');
  const junk = middleware(new Request(origin + '/matches?x=random&cb=1'));
  assert.equal(junk.status, 308);
  assert.equal(junk.headers.get('location'), origin + '/matches');
  const junkHighlights = middleware(new Request(origin + '/highlights?t=123'));
  assert.equal(junkHighlights.headers.get('location'), origin + '/highlights');
  assert.equal(middleware(new Request(origin + '/matches?fresh=1')), undefined);
  const today = new Date().toISOString().slice(0, 10);
  // W3-2 round 2: default-valued date/days canonicalise away entirely.
  assert.equal(middleware(new Request(origin + '/tv-schedule?date=' + today + '&days=8'))
    .headers.get('location'), origin + '/tv-schedule');
  // W3-2: days=2 is not a guide size the Worker honours (it falls back
  // to the 8-day default), so it canonicalises away instead of forking
  // the CDN cache key; a date outside -2..+7 collapses the same way.
  assert.equal(middleware(new Request(origin + '/tv-schedule?date=' + today + '&days=2'))
    .headers.get('location'), origin + '/tv-schedule');
  assert.equal(middleware(new Request(origin + '/tv-schedule?date=2020-01-01&days=8'))
    .headers.get('location'), origin + '/tv-schedule');
  assert.equal(middleware(new Request(origin + '/highlights?action=check'))
    .headers.get('location'), origin + '/highlights');
  assert.equal(middleware(new Request(origin + '/matches', { method: 'POST', body: '{}' })), undefined);
  const logo = middleware(new Request(origin + '/api/channel-logo?id=123e4567-e89b-12d3-a456-426614174000&x=1'));
  assert.equal(logo.headers.get('location'), origin + '/api/channel-logo?id=123e4567-e89b-12d3-a456-426614174000');
});

test('W3-14/W3-26/W3-27 storage redirect, origin gate, media HEAD', async () => {
  let called = false;
  await withFetch(async () => { called = true; return Response.json({}); }, async () => {
    const redirect = await proxy(new Request(
      origin + '/storage/v1/object/public/logos/a.png'));
    assert.equal(redirect.status, 302);
    assert.match(redirect.headers.get('location'),
      /supabase\.co\/storage\/v1\/object\/public\/logos\/a\.png$/);
    assert.equal(called, false);
    const blockedOrigin = await proxy(new Request(origin + '/rest/v1/matches', {
      method: 'DELETE', headers: { Origin: 'https://evil.example' },
    }));
    assert.equal(blockedOrigin.status, 403);
    assert.equal(called, false);
    const badAuth = await proxy(new Request(origin + '/auth/v1/admin/users'));
    assert.equal(badAuth.status, 404);
    assert.equal(called, false);
  });
  const methods = [];
  await withFetch(async (url, init) => {
    methods.push(init.method);
    return new Response(null, { status: 405 });
  }, async () => {
    const head = await proxy(new Request(origin + '/p/tok/seg.ts', { method: 'HEAD' }));
    assert.equal(head.status, 405);
    assert.deepEqual(methods, ['HEAD']);
  });
});

test('W3-25 logo 5xx is not CDN-cached and fake ?v= is not immutable', async () => {
  const { GET: logoGet } = await import('./api/channel-logo.js');
  await withFetch(async () => new Response('x', { status: 503 }), async () => {
    const failed = await logoGet(new Request(
      origin + '/api/channel-logo?id=123e4567-e89b-12d3-a456-426614174000'));
    assert.equal(failed.status, 502);
    assert.equal(failed.headers.get('cache-control'), 'no-store');
    assert.equal(failed.headers.get('vercel-cdn-cache-control'), null);
  });
  await withFetch(async () => new Response(new Uint8Array([0x89, 0x50]), {
    headers: { 'Content-Type': 'image/png', ETag: '"abcdef0123456789abcdef01"' },
  }), async () => {
    const fake = await logoGet(new Request(origin +
      '/api/channel-logo?id=123e4567-e89b-12d3-a456-426614174000&v=000000000000000000000000'));
    assert.doesNotMatch(fake.headers.get('cache-control'), /immutable/);
    await fake.arrayBuffer();
    const real = await logoGet(new Request(origin +
      '/api/channel-logo?id=123e4567-e89b-12d3-a456-426614174000&v=abcdef0123456789abcdef01'));
    assert.match(real.headers.get('cache-control'), /immutable/);
    await real.arrayBuffer();
  });
});

test('W3-2 middleware strips junk values of allowlisted params', async () => {
  const { default: middleware } = await import('./middleware.js');
  const cases = [
    ['/matches?v=random123', '/matches'],
    ['/matches?fresh=random', '/matches'],
    ['/matches?fresh=1&fresh=1', '/matches'],
    ['/tv-schedule?date=junk&days=999', '/tv-schedule'],
    ['/tv-schedule?date=' + new Date().toISOString().slice(0, 10) + '&days=8',
      '/tv-schedule'], // defaults canonicalise away (W3-2 round 2)
    ['/tv-schedule?days=1&fresh=1', null],
    ['/tv-schedule?fresh=1&days=1', '/tv-schedule?days=1&fresh=1'],
    ['/highlights?offset=20&action=catalog', '/highlights?offset=20'],
    ['/highlights?action=catalog&offset=0', '/highlights'],
    ['/highlights?entry_id=abc', '/highlights'],
    ['/highlights?offset=10000', null], // Worker bound is 15000, not 5000
    ['/sources/repository/matches?limit=500', '/sources/repository/matches'],
    ['/sources/repository/matches?date=2020-01-01', null], // any real date
    ['/sources/repository/matches?offset=200&limit=100',
      '/sources/repository/matches?limit=100&offset=200'], // order sorted
    ['/channels?fresh=1', null],
    ['/highlights?metadata_only=1', '/highlights'], // B3-06 unused param stripped
    ['/matches?limit=10&offset=20', '/matches'], // B3-06 per-route allowlist
    ['/sources/repository/matches?limit=50&offset=0', null],
    ['/sources/soco/matches?x=1', '/sources/soco/matches'],
    ['/api/channel-logo?id=junk&v=xyz', '/api/channel-logo'],
    ['/api/channel-logo?team=2964&v=abcdef0123456789abcdef01', null],
    ['/channel-logos/123e4567-e89b-12d3-a456-426614174000?v=random',
      '/channel-logos/123e4567-e89b-12d3-a456-426614174000'],
  ];
  for (const [path, expected] of cases) {
    const result = middleware(new Request(origin + path));
    if (expected === null) assert.equal(result, undefined, path);
    else assert.equal(result.headers.get('location'), origin + expected, path);
  }
});

test('W3-25 logo HEAD falls back to a cancelled GET when Worker refuses HEAD', async () => {
  const { HEAD: logoHead } = await import('./api/channel-logo.js');
  const methods = [];
  await withFetch(async (url, init) => {
    methods.push(init.method);
    if (init.method === 'HEAD') return new Response(null, { status: 405 });
    return new Response(new Uint8Array([0x89, 0x50]),
      { headers: { 'Content-Type': 'image/png', ETag: '"abc"' } });
  }, async () => {
    const head = await logoHead(new Request(
      origin + '/api/channel-logo?id=123e4567-e89b-12d3-a456-426614174000',
      { method: 'HEAD' }));
    assert.equal(head.status, 200);
    assert.equal(head.headers.get('etag'), '"abc"');
    assert.deepEqual(methods, ['HEAD', 'GET']);
  });
});

test('W3-15 single-line MPD streams before EOF and rewrites origins', async () => {
  const worker = 'https://football-api.nyeinchanaung.us.ci';
  const filler = '<SegmentTemplate media="seg-$Number$.m4s" startNumber="1"/>'
    .repeat(300);
  const mpd = '<MPD><BaseURL>' + worker + '/p/tok/</BaseURL>' + filler +
    '<Period><BaseURL>' + worker + '/p/tok2/</BaseURL></Period></MPD>';
  let release;
  const gate = new Promise((resolve) => { release = resolve; });
  await withFetch(async () => new Response(new ReadableStream({
    async start(controller) {
      controller.enqueue(new TextEncoder().encode(mpd.slice(0, 9000)));
      await gate;
      controller.enqueue(new TextEncoder().encode(mpd.slice(9000)));
      controller.close();
    },
  }), { headers: { 'Content-Type': 'application/dash+xml' } }), async () => {
    const response = await proxy(new Request(origin + '/p/tok/manifest.mpd'));
    const reader = response.body.getReader();
    const first = await reader.read();
    assert.equal(first.done, false);
    const head = new TextDecoder().decode(first.value);
    assert.ok(head.includes(origin + '/p/tok/'), head.slice(0, 200));
    assert.ok(!head.includes(new URL(worker).hostname));
    release();
    let rest = '';
    for (;;) {
      const { done, value } = await reader.read();
      if (done) break;
      rest += new TextDecoder().decode(value);
    }
    assert.ok((head + rest).includes(origin + '/p/tok2/'));
    assert.ok(!(head + rest).includes(new URL(worker).hostname));
  });
});

test('audit3 integration: middleware keeps highlights/source pagination, proxy scopes OPTIONS', async () => {
  const { default: middleware } = await import('./middleware.js');
  // B3-06 highlights params and repository limit/offset survive the edge;
  // junk values of the same params are canonicalised away.
  assert.equal(middleware(new Request(origin + '/highlights?offset=20&query=arsenal')), undefined);
  assert.equal(middleware(new Request(origin + '/highlights?action=details&entry_id=dasfootball%3Aabc&refresh=1')), undefined);
  assert.equal(middleware(new Request(origin + '/sources/repository/matches?limit=100&offset=200')), undefined);
  assert.equal(middleware(new Request(origin + '/highlights?offset=99999')).headers.get('location'), origin + '/highlights');
  assert.equal(middleware(new Request(origin + '/highlights?action=BAD!')).headers.get('location'), origin + '/highlights');
  assert.equal(middleware(new Request(origin + '/sources/repository/matches?limit=99999')).headers.get('location'),
    origin + '/sources/repository/matches');
  // Scoped preflight: wanted method must be allowed on the route.
  const okPreflight = await proxy(new Request(origin + '/matches', {
    method: 'OPTIONS', headers: { 'Access-Control-Request-Method': 'GET' } }));
  assert.equal(okPreflight.status, 204);
  const badPreflight = await proxy(new Request(origin + '/matches', {
    method: 'OPTIONS', headers: { 'Access-Control-Request-Method': 'DELETE' } }));
  assert.equal(badPreflight.status, 405);
  // Highlights junk params are stripped before upstream, legit ones kept.
  const seen = [];
  await withFetch(async (url) => { seen.push(String(url)); return Response.json({ ok: true }); }, async () => {
    const response = await proxy(new Request(
      origin + '/highlights?action=catalog&offset=20&evil=1&refresh=yes&metadata_only=9'));
    assert.equal(response.status, 200);
    await response.body.cancel();
    const upstream = new URL(seen[0]);
    assert.equal(upstream.searchParams.has('action'), false); // default stripped
    assert.equal(upstream.searchParams.get('offset'), '20');
    assert.equal(upstream.searchParams.has('evil'), false);
    assert.equal(upstream.searchParams.has('refresh'), false);
    assert.equal(upstream.searchParams.has('metadata_only'), false);
  });
});

test('W3-14 media body is byte-capped while streaming', async () => {
  const chunk = new Uint8Array(1024 * 1024);
  await withFetch(async () => new Response(new ReadableStream({
    pull(stream) { stream.enqueue(chunk); },
  }), { headers: { 'Content-Type': 'video/mp2t' } }), async () => {
    const response = await proxy(new Request(origin + '/p/tok/seg.ts',
      { headers: { 'x-real-ip': '203.0.113.99' } }));
    assert.equal(response.status, 200);
    await assert.rejects(async () => {
      const reader = response.body.getReader();
      for (;;) { const { done } = await reader.read(); if (done) break; }
    });
  });
});

test('W3-13 empty client IP is bounded, not fail-open', async () => {
  let calls = 0;
  await withFetch(async () => { calls++; return Response.json({ ok: true }); },
    async () => {
      let limited = 0;
      // service-health cap is 10/min/IP; the shared no-IP bucket is x8.
      for (let i = 0; i < 90; i++) {
        const response = await proxy(new Request(origin + '/service-health'));
        if (response.status === 429) limited++;
        await response.body?.cancel();
      }
      assert.ok(limited > 0, 'no-IP requests must eventually rate-limit');
    });
});

test('#76 aggregate /p/ byte budget bounds one token+IP per minute', async () => {
  process.env.RELAY_MEDIA_BYTES_PER_MINUTE = '2048';
  try {
    await withFetch(async () => new Response(new Uint8Array(1500),
      { headers: { 'Content-Type': 'video/mp2t' } }), async () => {
      const url = origin + '/p/bytebudgettoken123456/segment.ts';
      const first = await proxy(new Request(url,
        { headers: { 'x-real-ip': '203.0.113.55' } }));
      assert.equal(first.status, 200);
      await first.arrayBuffer();
      const second = await proxy(new Request(url,
        { headers: { 'x-real-ip': '203.0.113.55' } }));
      // Second response starts (budget not yet exhausted) but its
      // stream errors once the aggregate cap is crossed.
      await assert.rejects(second.arrayBuffer());
      const third = await proxy(new Request(url,
        { headers: { 'x-real-ip': '203.0.113.55' } }));
      assert.equal(third.status, 429, 'exhausted budget refused pre-fetch');
      await third.body?.cancel();
    });
  } finally { delete process.env.RELAY_MEDIA_BYTES_PER_MINUTE; }
});

test('#76 empty-IP credentialed bucket uses the small multiplier', async () => {
  await withFetch(async () => Response.json({ ok: true }), async () => {
    let limited = 0;
    // relay-auth cap 48/min; no-IP credentialed multiplier is x2=96,
    // not the public x8=384.
    for (let i = 0; i < 110; i++) {
      const response = await proxy(new Request(origin + '/auth/v1/otp',
        { method: 'POST', body: '{}' }));
      if (response.status === 429) limited++;
      await response.body?.cancel();
    }
    assert.ok(limited > 0, 'no-IP auth must limit at the small bucket');
  });
});
