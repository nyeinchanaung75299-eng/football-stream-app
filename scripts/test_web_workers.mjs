import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import viewerProxy from '../cloudflare/viewer-proxy/src/index.js';
import backup from '../cloudflare/network-backup/_worker.js';
import altare from '../tools/altare-channels/index.js';

async function withFetch(stub, action) {
  const previous = globalThis.fetch;
  globalThis.fetch = stub;
  try { return await action(); } finally { globalThis.fetch = previous; }
}

test('W-40 viewer-proxy preserves build stamp and keeps JSON fresh', async () => {
  const seen = [];
  await withFetch(async (url, init) => {
    seen.push({ url: String(url), cf: init.cf, range: init.headers.Range });
    return new Response('x', { status: 200, headers: { 'Content-Type': 'text/javascript' } });
  }, async () => {
    const main = await viewerProxy.fetch(new Request(
      'https://nca.example/main.dart.js?v=build42&junk=1', { headers: { Range: 'bytes=0-9' } }));
    assert.equal(seen[0].url,
      'https://nyeinchanaung75299-eng.github.io/football-stream-app/main.dart.js?v=build42');
    assert.equal(seen[0].range, 'bytes=0-9');
    assert.match(main.headers.get('Cache-Control'), /immutable/);
    assert.equal(seen[0].cf.cacheTtlByStatus['404-499'] ?? seen[0].cf.cacheTtlByStatus['400-499'], 0);
    const mirror = await viewerProxy.fetch(new Request('https://nca.example/matches.json'));
    assert.match(mirror.headers.get('Cache-Control'), /max-age=60/);
  });
});

test('W-41/W-47 viewer-proxy rejects encoded traversal and boots admin shell', async () => {
  assert.equal((await viewerProxy.fetch(new Request(
    'https://nca.example/football-stream-app/%2e%2e%2fsecret'))).status, 404);
  await withFetch(async (url) => new Response(String(url), { status: 200 }), async () => {
    const deep = await viewerProxy.fetch(new Request(
      'https://nca.example/football-stream-app/admin/users/42'));
    assert.equal(await deep.text(),
      'https://nyeinchanaung75299-eng.github.io/football-stream-app/admin/index.html');
    assert.equal(deep.headers.get('X-Frame-Options'), 'DENY');
  });
  await withFetch(async () => new Response(null,
    { status: 302, headers: { Location: 'https://evil.example/x' } }), async () => {
    assert.equal((await viewerProxy.fetch(new Request(
      'https://nca.example/football-stream-app/main.dart.js'))).status, 502);
  });
});

test('W-42 cloudflare backup parity: channels, sources, ClearKey POST, CORS', async () => {
  const calls = [];
  const env = { PUBLIC_API: { fetch: async (request) => {
    calls.push({ path: new URL(request.url).pathname, method: request.method });
    return Response.json({ ok: true });
  } } };
  for (const [path, method] of [['/channels', 'GET'], ['/tv-schedule', 'GET'],
      ['/sources/soco/streams', 'POST'], ['/p/tok/clearkey', 'POST']]) {
    const response = await backup.fetch(
      new Request('https://backup.example' + path, { method, body: method === 'POST' ? '{}' : undefined }), env);
    assert.equal(response.status, 200, path);
    assert.equal(response.headers.get('Access-Control-Allow-Origin'), '*');
    await response.text();
  }
  assert.deepEqual(calls.map(c => c.method), ['GET', 'GET', 'POST', 'POST']);
  const preflight = await backup.fetch(new Request('https://backup.example/p/tok/clearkey',
    { method: 'OPTIONS' }), env);
  assert.match(preflight.headers.get('Access-Control-Allow-Headers'), /Authorization/);
  assert.equal((await backup.fetch(new Request('https://backup.example/admin/x'), env)).status, 404);
});

test('W-43 altare serves catalogue with zero KV and HEAD/OPTIONS', async () => {
  globalThis.caches = { default: {
    match: async () => undefined, put: async () => {},
  } };
  let kvTouched = false;
  const env = { NCA_PUBLISHABLE_KEY: 'test-key',
    CACHE: { get: async () => { kvTouched = true; }, put: async () => { kvTouched = true; } } };
  await withFetch(async () => Response.json([{ id: '1', name: 'A' }]), async () => {
    const response = await altare.fetch(new Request('https://altare.example/channels'), env, {});
    assert.equal(response.status, 200);
    assert.match(response.headers.get('Cache-Control'), /s-maxage=300, stale-while-revalidate/);
    assert.equal((await response.json()).channels.length, 1);
    assert.equal((await altare.fetch(new Request('https://altare.example/channels',
      { method: 'OPTIONS' }), env, {})).status, 204);
    const head = await altare.fetch(new Request('https://altare.example/channels',
      { method: 'HEAD' }), env, {});
    assert.equal(head.status, 200);
    assert.equal(await head.text(), '');
  });
  assert.equal(kvTouched, false);
});

test('W-37/W-38/W-39 web-entry caches stamped assets, deep-links, secures admin', () => {
  const cfg = JSON.parse(readFileSync(new URL('../vercel/web-entry/vercel.json', import.meta.url)));
  const headerText = JSON.stringify(cfg.headers);
  // W3-1: build-stamped ?v= assets are immutable for a year so repeat
  // visits cost zero Vercel bandwidth. A junk ?v= only ever caches under
  // its own key; the shell always references the real build stamp.
  assert.match(headerText, /max-age=31536000, s-maxage=31536000, immutable/);
  assert.match(headerText, /frame-ancestors 'none'/);
  assert.match(headerText, /X-Content-Type-Options/);
  // W3-1: admin redirects to the Cloudflare mirror instead of consuming
  // Vercel bandwidth; W3-5 root deep links boot the viewer shell.
  assert.ok(cfg.redirects.some(r => r.source === '/admin' &&
    r.destination.includes('/admin/')));
  assert.ok(!cfg.rewrites.some(r => r.destination.includes('/admin/')),
    'admin must not be proxied through Vercel');
  assert.ok(cfg.rewrites.some(r => r.source === '/' && r.destination.endsWith('/index.html')));
  assert.ok(cfg.rewrites.some(r => r.source === '/:path([^.]*)'));
  // W3-6/B3: long ?v= cache only on asset extensions, never HTML/JSON.
  const immutable = cfg.headers.filter(h =>
    h.headers.some(x => x.value.includes('immutable')));
  assert.ok(immutable.length >= 1);
  for (const rule of immutable) {
    assert.ok(!/html|json/.test(rule.source), rule.source);
    // ?v=-stamped assets, or the path-addressed canvaskit-<build>/ dir.
    assert.ok(rule.has?.some(h => h.type === 'query' && h.key === 'v') ||
      rule.source.includes('canvaskit-:build'), rule.source);
  }
  // W3-5: exact admin paths deny framing too.
  for (const source of ['/admin', '/football-stream-app/admin']) {
    assert.ok(cfg.headers.some(h => h.source === source &&
      h.headers.some(x => x.key === 'X-Frame-Options' && x.value === 'DENY')), source);
  }
});

test('Q-1 health endpoints publish BUILD_SHA on viewer-proxy/backup/altare', async () => {
  const vp = await viewerProxy.fetch(
    new Request('https://nca.example/health'), { BUILD_SHA: 'abc123' });
  assert.equal((await vp.json()).sha, 'abc123');
  const bk = await backup.fetch(new Request('https://backup.example/health'),
    { BUILD_SHA: 'def456', PUBLIC_API: { fetch: async () => { throw new Error('must not proxy'); } } });
  const bkBody = await bk.json();
  assert.equal(bkBody.sha, 'def456');
  assert.equal(bkBody.service, 'nca-network-backup');
  const al = await altare.fetch(new Request('https://altare.example/health'),
    { BUILD_SHA: 'ghi789' }, {});
  assert.equal((await al.json()).sha, 'ghi789');
  const unstamped = await viewerProxy.fetch(new Request('https://nca.example/health'), {});
  assert.equal((await unstamped.json()).sha, null);
});
