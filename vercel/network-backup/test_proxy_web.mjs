import assert from 'node:assert/strict';
import test from 'node:test';
import { GET as proxy } from './api/proxy.js';
import { GET as logo } from './api/channel-logo.js';

// Split from test_proxy.mjs (giant-file ratchet); same harness. The
// rate-limit bucket order-dependent tests stay in test_proxy.mjs.
const origin = 'https://backup.example';
const worker = 'https://football-api.nyeinchanaung.us.ci';

async function withFetch(stub, action) {
  const previous = globalThis.fetch;
  globalThis.fetch = stub;
  try { return await action(); } finally { globalThis.fetch = previous; }
}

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
  await withFetch(async () => new Response(
    Buffer.from('89504e470d0a1a0a0000000d49484452', 'hex'), {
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
    ['/matches?fresh=1&fresh=1', '/matches?fresh=1'], // W-13 first wins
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
    ['/api/channel-logo?team=2964&v=abcdef0123456789abcdef01', '/api/channel-logo?team=2964'], // W-6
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

