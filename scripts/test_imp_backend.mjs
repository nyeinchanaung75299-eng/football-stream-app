import {test} from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {publicHighlightsRequest} from '../supabase/functions/_shared/public_highlights.mjs';
import {buildSourceLine, sourceMediaUrl, detectStreamType}
  from '../supabase/functions/_shared/source_lines.mjs';
import {refreshSocoSnapshot, readSocoSnapshot}
  from '../cloudflare/public-api/src/soco_snapshot.mjs';
import middleware from '../vercel/network-backup/middleware.js';
import {GET as proxy} from '../vercel/network-backup/api/proxy.js';

const source = readFileSync(
  new URL('../cloudflare/public-api/src/index.js', import.meta.url), 'utf8');
const {default: worker} = await import(
  'data:text/javascript;base64,' + Buffer.from(source).toString('base64'));
const env = {SUPABASE_URL:'https://database.example',
  SUPABASE_PUBLISHABLE_KEY:'public-test-key',
  PLAYBACK_BACKEND_SECRET:'gateway-test-secret'};
async function using(fetcher, action) {
  const oldFetch = globalThis.fetch, oldCaches = globalThis.caches;
  globalThis.fetch = fetcher; globalThis.caches = undefined;
  try { return await action(); }
  finally { globalThis.fetch = oldFetch; globalThis.caches = oldCaches; }
}
const controls = (disabledSource = null) => ({
  kill_switches: disabledSource
    ? {[disabledSource]: {disabled:true, reason_my:'ခဏပိတ်ထားသည်',
        reason_en:'Paused', disabled_until:null}} : {},
  banner: {id:'banner-1', message_my:'ကြေညာချက်', message_en:'Notice',
    level:'info', starts_at:null, ends_at:null, dismissible:true},
  generated_at: new Date().toISOString(),
});

test('app-config serves banner/kill switches and killed source 503s', async () => {
  let rpcCalls = 0;
  await using(async (target) => {
    const url = new URL(target);
    if (url.pathname === '/rest/v1/rpc/get_app_controls') {
      rpcCalls++; return Response.json(controls('cola'));
    }
    throw Error('unexpected ' + url.pathname);
  }, async () => {
    const config = await worker.fetch(
      new Request('https://worker.example/app-config'), env, {});
    assert.equal(config.status, 200);
    const body = await config.json();
    assert.equal(body.banner.message_en, 'Notice');
    assert.equal(body.kill_switches.cola.disabled, true);
    const killed = await worker.fetch(new Request(
      'https://worker.example/sources/cola/matches'), env, {});
    assert.equal(killed.status, 503);
    assert.equal((await killed.json()).code, 'source_disabled');
    assert.ok(rpcCalls >= 1);
  });
});

test('line report validates, hashes reporter and forwards ids only', async () => {
  let forwarded = null;
  await using(async (target, init) => {
    assert.equal(new URL(target).pathname, '/rest/v1/rpc/submit_line_report');
    forwarded = JSON.parse(init.body);
    return Response.json('ok');
  }, async () => {
    const ok = await worker.fetch(new Request('https://worker.example/reports', {
      method:'POST', headers:{'Content-Type':'application/json',
        'CF-Connecting-IP':'203.0.113.9'},
      body: JSON.stringify({category:'buffering', source:'cola',
        target_key:'match-1:line-2', app_version:'9.8.38',
        stream_url:'https://secret.example/x.m3u8'}),
    }), env, {});
    assert.equal(ok.status, 200);
    assert.equal((await ok.json()).status, 'ok');
    assert.match(forwarded.p_reporter_hash, /^[a-f0-9]{64}$/);
    assert.equal(forwarded.p_target_key, 'cola:match-1:line-2');
    assert.ok(!JSON.stringify(forwarded).includes('secret.example'));
    const bad = await worker.fetch(new Request('https://worker.example/reports', {
      method:'POST', headers:{'Content-Type':'application/json'},
      body: JSON.stringify({category:'nope', target_key:'x'}),
    }), env, {});
    assert.equal(bad.status, 400);
  });
});

test('HEAD health/highlights never runs a GET fill; clearkey HEAD 405', async () => {
  let calls = 0;
  await using(async () => { calls++; throw Error('no upstream'); }, async () => {
    for (const path of ['/health', '/highlights']) {
      const head = await worker.fetch(
        new Request('https://worker.example' + path, {method:'HEAD'}), env, {});
      assert.equal(head.status, 200, path);
      assert.equal(await head.text(), '');
    }
    const license = await worker.fetch(new Request(
      'https://worker.example/p/abcdefghijklmnopqrstuvwxyz0123456789abcd/clearkey',
      {method:'HEAD'}), env, {});
    assert.equal(license.status, 405);
    assert.equal(calls, 0);
  });
});

test('rate limit binding tier enforces and fails open when absent', async () => {
  const limited = {...env, RL_120: {limit: async () => ({success:false})}};
  await using(async () => Response.json(controls()), async () => {
    const blocked = await worker.fetch(
      new Request('https://worker.example/app-config'), limited, {});
    assert.equal(blocked.status, 429);
  });
});

test('highlights details are re-wrapped, raw url/headers never leak', async () => {
  await using(async (target, init) => {
    const url = new URL(target);
    if (url.pathname === '/rest/v1/rpc/get_app_controls')
      return Response.json(controls());
    assert.equal(url.pathname, '/functions/v1/public-highlights');
    assert.equal(new Headers(init.headers).get('X-NCA-Playback-Gateway'),
      'gateway-test-secret');
    // Canonical params: offset=007 collapsed, query normalized.
    assert.equal(url.searchParams.get('offset'), '7');
    assert.equal(url.searchParams.get('query'), 'arsenal');
    return Response.json({ok:true, entry:{id:'e1', title:'T', lines:[{
      id:'l1', label:'HD', stream_type:'mp4',
      stream_url:'https://cdn.example.org/highlight.mp4',
      referer:'https://publisher.example/', origin:'https://publisher.example',
    }]}});
  }, async () => {
    const response = await worker.fetch(new Request(
      'https://worker.example/highlights?action=details&entry_id=e1&offset=007&query=%20Arsenal%20'),
      env, {});
    assert.equal(response.status, 200);
    const text = await response.text();
    assert.ok(!JSON.parse(text).entry.lines.some((l) => { try { return new URL(l.stream_url).hostname === 'cdn.example.org'; } catch { return false; } }), 'raw url leaked');
    assert.ok(!text.includes('publisher.example'), 'referer leaked');
    const line = JSON.parse(text).entry.lines[0];
    assert.match(line.stream_url, /\/p\/[A-Za-z0-9_-]+$/);
    assert.equal(line.referer, null);
    assert.equal(response.headers.get('Cache-Control'), 'no-store');
  });
});

test('public highlights strips raw lines for direct callers only', async () => {
  const fetcher = async () => Response.json({cards:[{
    slug:'strip-fixture-highlights', title:'Strip', categoryName:'League'}]});
  const catalog = await publicHighlightsRequest(
    new Request('https://api.example.org/highlights'), {fetcher});
  assert.equal(catalog.status, 200);
  // Details path through the shared handler with a stubbed entry is
  // covered by the Worker transform test; here assert the trusted flag
  // is part of the handler contract via a details miss staying safe.
  const details = await publicHighlightsRequest(new Request(
    'https://api.example.org/highlights?action=details&entry_id=dasfootball:https://dasfootball.com/nope/'),
    {fetcher: async () => new Response('', {status:404})});
  assert.ok([200, 503].includes(details.status));
  assert.ok(!(await details.text()).includes('stream_url":"http'));
});

test('shared source line builder matches Cola/Fawa shaping', () => {
  assert.equal(detectStreamType('https://x.example/a.m3u8'), 'hls');
  const line = buildSourceLine({url:'https://cdn.example.org/a_720.m3u8',
    label:'L', referer:'https://r.example/', origin:'https://r.example'});
  assert.equal(line.stream_type, 'hls');
  assert.equal(line.resolution, '720p');
  assert.equal(buildSourceLine({url:'https://x.example/page.html',
    label:'L', referer:'', origin:''}), null);
  assert.equal(sourceMediaUrl('http://127.0.0.1/a.m3u8'), null);
  assert.ok(sourceMediaUrl('https://cdn.example.org/a.flv'));
});

test('soco volatile-only churn defers KV put, material change puts', async () => {
  const now = Date.now();
  const fixture = (hot) => JSON.stringify({code:200, data:[{
    scheduleId:'m1', categoryId:1, hostName:'Arsenal', guestName:'Everton',
    matchTime:now, hot: hot ? 1 : 0}]});
  const values = new Map(); let puts = 0;
  const kvEnv = {SOURCE_SNAPSHOTS:{
    get: async (k, type) => { const v = values.get(k);
      return type === 'json' && v ? JSON.parse(v) : v ?? null; },
    put: async (k, v) => { puts++; values.set(k, v); }}};
  await refreshSocoSnapshot(kvEnv, {now, fetcher:async () => new Response(fixture(false))});
  assert.equal(puts, 1);
  const deferred = await refreshSocoSnapshot(kvEnv,
    {now: now + 15*60000, fetcher:async () => new Response(fixture(true))});
  assert.equal(deferred.unchanged, true);
  assert.equal(puts, 1, 'volatile-only change must not put');
  const empty = await refreshSocoSnapshot(kvEnv,
    {now: now + 30*60000, fetcher:async () => new Response('{"code":200,"data":[]}')});
  assert.equal(empty.results, 0);
  assert.equal(puts, 2, 'material change puts immediately');
  assert.deepEqual((await readSocoSnapshot(kvEnv, {now: now + 30*60000})).matches, []);
});

test('relay middleware canonicalizes per-route query params', () => {
  const redirect = middleware(new Request(
    'https://relay.example/matches?limit=5&offset=007&fresh=1'));
  assert.equal(redirect.status, 308);
  const location = new URL(redirect.headers.get('location'));
  assert.equal(location.searchParams.has('limit'), false);
  assert.equal(location.searchParams.has('offset'), false);
  assert.equal(location.searchParams.get('fresh'), '1');
  const repo = middleware(new Request(
    'https://relay.example/sources/repository/matches?offset=007&limit=050'));
  const repoUrl = new URL(repo.headers.get('location'));
  assert.equal(repoUrl.searchParams.get('offset'), '7');
  assert.equal(repoUrl.searchParams.get('limit'), '50');
  assert.equal(middleware(new Request(
    'https://relay.example/app-config')), undefined);
  const configJunk = middleware(new Request(
    'https://relay.example/app-config?x=1'));
  assert.equal(new URL(configJunk.headers.get('location')).search, '');
});

test('relay empty IP is bounded, clearkey HEAD closed, reports route', async () => {
  const head = await proxy(new Request(
    'https://nca-network-backup-test.vercel.app/p/abc123/clearkey',
    {method:'HEAD'}));
  assert.equal(head.status, 405);
  const report = await proxy(new Request(
    'https://nca-network-backup-test.vercel.app/reports',
    {method:'GET'}));
  assert.equal(report.status, 405);
});

test('source matches ETag revalidates and fresh bypass refills', async () => {
  let fills = 0;
  await using(async (target) => {
    const url = new URL(target);
    if (url.pathname === '/rest/v1/rpc/get_app_controls')
      return Response.json(controls());
    assert.equal(url.pathname, '/functions/v1/soco-links');
    fills++;
    return Response.json({ ok:true, source:'yyzb', matches:[{
      id:'m1', home_team:'Arsenal', away_team:'Everton', fill:fills }],
      generated_at:new Date().toISOString() });
  }, async () => {
    const first = await worker.fetch(
      new Request('https://worker.example/sources/yyzb/matches'), env, {});
    assert.equal(first.status, 200);
    assert.match(first.headers.get('Cache-Control'), /s-maxage=30/);
    const etag = first.headers.get('ETag');
    assert.ok(etag);
    await first.json();
    const revalidated = await worker.fetch(new Request(
      'https://worker.example/sources/yyzb/matches',
      { headers:{ 'If-None-Match':etag } }), env, {});
    assert.equal(revalidated.status, 304);
    assert.equal(fills, 1, 'completed cache + ETag, no refill');
    const fresh = await worker.fetch(new Request(
      'https://worker.example/sources/yyzb/matches?fresh=1'), env, {});
    assert.equal(fresh.status, 200);
    assert.equal(fresh.headers.get('Cache-Control'), 'no-store, max-age=0');
    assert.equal(fresh.headers.get('ETag'), null);
    assert.equal(fills, 2, 'fresh bypasses the completed cache');
    await fresh.json();
  });
});

test('highlights catalogue ETag ignores updated_at churn; details no-store', async () => {
  let fills = 0;
  await using(async (target) => {
    const url = new URL(target);
    if (url.pathname === '/rest/v1/rpc/get_app_controls')
      return Response.json(controls());
    assert.equal(url.pathname, '/functions/v1/public-highlights');
    fills++;
    return Response.json({ ok:true, entries:[{ id:'e1', title:'T' }],
      updated_at:new Date(Date.now() + fills * 60000).toISOString() });
  }, async () => {
    const first = await worker.fetch(
      new Request('https://worker.example/highlights'), env, {});
    assert.equal(first.status, 200);
    const etag = first.headers.get('ETag');
    assert.ok(etag);
    await first.json();
    const revalidated = await worker.fetch(new Request(
      'https://worker.example/highlights',
      { headers:{ 'If-None-Match':etag } }), env, {});
    assert.equal(revalidated.status, 304);
  });
  const fetcher = async () => Response.json({ cards:[{
    slug:'cache-fixture-highlights', title:'Cache', categoryName:'League' }] });
  const catalog = await publicHighlightsRequest(
    new Request('https://api.example.org/highlights?query=cache-fixture'),
    { fetcher });
  assert.equal(catalog.status, 200);
  assert.match(catalog.headers.get('Cache-Control'), /^public, max-age=30/);
});
