import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { test } from 'node:test';
import { probeStreamFirstChunk } from '../supabase/functions/_shared/stream_probe.mjs';

const source = readFileSync(new URL('../cloudflare/public-api/src/index.js', import.meta.url), 'utf8') +
  '\nexport { loadStreamMetadata, protectedClientLinks };';
const { default: worker, loadStreamMetadata, protectedClientLinks } = await import(
  'data:text/javascript;base64,' + Buffer.from(source).toString('base64'),
);
const env = {
  SUPABASE_URL: 'https://db.example.com', SUPABASE_PUBLISHABLE_KEY: 'test-public',
  PLAYBACK_BACKEND_SECRET: 'test-gateway-secret',
};
const matchId = '00000000-0000-4000-8000-000000000001';
const originalFetch = globalThis.fetch;
const realTimeout = globalThis.setTimeout;
test('Admin gateway forwards in-budget input with an upstream deadline', async () => {
  globalThis.fetch = async (url, options) => {
    assert.equal(new URL(url).pathname, '/functions/v1/football-fixtures');
    assert.ok(options.signal instanceof AbortSignal);
    assert.deepEqual(JSON.parse(options.body), { mode: 'today' });
    return Response.json({ fixtures: [] });
  };
  try {
    const result = await worker.fetch(new Request('https://api.example.com/admin/functions/football-fixtures', {
      method: 'POST',
      headers: { Authorization: 'Bearer fixture-token', 'Content-Type': 'application/json' },
      body: JSON.stringify({ mode: 'today' }),
    }), env);
    assert.equal(result.status, 200);
    assert.deepEqual(await result.json(), { fixtures: [] });
    assert.equal(result.headers.get('Cache-Control'), 'no-store');
  } finally {
    globalThis.fetch = originalFetch;
  }
});
test('retired Totalsportek playback never contacts a provider or exposes lines', async () => {
  const previous = globalThis.fetch;
  const choices=[{label:'Alternative player',url:'https://player.example.org/event/12345'}];
  globalThis.fetch = async () => Response.json({ok:true,source:'totalsportek',lines:[],external_players:choices});
  try {
    const result=await worker.fetch(new Request('https://api.example.com/sources/totalsportek/streams',{
      method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({page_url:'https://totalsportekl.is/Home-vs-Away/12345'})
    }),env);
    assert.equal(result.status,405);
    const payload=await result.json();assert.equal(payload.external_players,undefined);
    assert.equal(payload.streams,undefined);
  } finally {globalThis.fetch=previous;}
});
const pause = ms => new Promise(resolve => realTimeout(resolve, ms));

function withShortDeadlines() {
  globalThis.setTimeout = (fn, ms, ...args) => realTimeout(fn, ms >= 5000 ? 25 : ms, ...args);
  return () => { globalThis.setTimeout = realTimeout; };
}
function stalledResponse(signal, type = 'application/json') {
  let cancelled = false;
  return new Response(new ReadableStream({
    start(controller) {
      signal.addEventListener('abort', () => {
        if (!cancelled) controller.error(new DOMException('Aborted', 'AbortError'));
      }, { once: true });
    },
    cancel() { cancelled = true; },
  }), { headers: { 'Content-Type': type } });
}

test('stream metadata is one secret-gated RPC and preserves empty versus missing matches', async () => {
  let valid = true;
  let calls = 0;
  globalThis.fetch = async (url, options) => {
    calls++;
    assert.equal(new URL(url).pathname, '/rest/v1/rpc/get_stream_metadata_for_gateway');
    assert.equal(options.method, 'POST');
    assert.deepEqual(JSON.parse(options.body), { p_match_id: matchId, p_secret: env.PLAYBACK_BACKEND_SECRET });
    return Response.json({ match_valid: valid, streams: [] });
  };
  try {
    const request = () => new Request(`https://api.example.com/matches/${matchId}/streams`);
    const empty = await worker.fetch(request(), env);
    assert.equal(empty.status, 200);
    assert.deepEqual((await empty.json()).streams, []);
    assert.equal(calls, 1);
    valid = false;
    const missing = await worker.fetch(request(), env);
    assert.equal(missing.status, 404);
    assert.equal(calls, 2);
  } finally { globalThis.fetch = originalFetch; }
});

test('channel catalog and lines use a secret-gated protected gateway', async () => {
  const channelId = '00000000-0000-4000-8000-000000000002';
  const upstream = 'https://media.example.com/live.m3u8';
  globalThis.fetch = async (url, options) => {
    const path = new URL(url).pathname;
    if (path === '/rest/v1/channels') return Response.json([
      {id: channelId, name: 'Sports', category: 'Sports'}]);
    assert.equal(path, '/rest/v1/rpc/get_channel_metadata_for_gateway');
    assert.deepEqual(JSON.parse(options.body), {
      p_channel_id: channelId, p_secret: env.PLAYBACK_BACKEND_SECRET});
    return Response.json({channel_valid: true, streams: [{
      id: 'one', label: 'Server 1', stream_url: upstream,
      stream_type: 'hls', is_active: true, health_status: 'unknown',
    }]});
  };
  try {
    const catalog = await worker.fetch(new Request('https://api.example.com/channels'), env);
    assert.equal(catalog.status, 200);
    assert.equal((await catalog.json()).channels[0].name, 'Sports');
    const response = await worker.fetch(new Request(
      `https://api.example.com/channels/${channelId}/streams`), env);
    assert.equal(response.status, 200);
    const data = await response.json();
    assert.equal(data.stream_count, 1);
    assert.equal(data.streams[0].protected_proxy, true);
    assert.ok(data.streams[0].stream_url.startsWith('https://api.example.com/p/'));
    assert.equal(JSON.stringify(data).includes(upstream), false);
  } finally { globalThis.fetch = originalFetch; }
});

test('only a missing new RPC uses legacy validation; outage does not duplicate requests', async () => {
  const paths = [];
  globalThis.fetch = async url => {
    const path = new URL(url).pathname; paths.push(path);
    if (path.endsWith('get_stream_metadata_for_gateway')) return new Response('', { status: 404 });
    if (path === '/rest/v1/matches') return Response.json([{ id: matchId }]);
    return Response.json([]);
  };
  try {
    assert.deepEqual(await loadStreamMetadata(env, matchId), { match_valid: true, streams: [] });
    assert.equal(paths.length, 3);
    paths.length = 0;
    globalThis.fetch = async url => { paths.push(new URL(url).pathname); return new Response('', { status: 503 }); };
    await assert.rejects(loadStreamMetadata(env, matchId), error => error.status === 503);
    assert.equal(paths.length, 1);
  } finally { globalThis.fetch = originalFetch; }
});

test('stream configuration stops when a successful metadata body stalls', async () => {
  const restore = withShortDeadlines();
  globalThis.fetch = async (_, { signal }) => stalledResponse(signal);
  try {
    await assert.rejects(loadStreamMetadata(env, matchId), { name: 'AbortError' });
  } finally { restore(); globalThis.fetch = originalFetch; }
});

async function protectedUrl(type) {
  const rows = await protectedClientLinks([{
    id: 'line', label: 'test', is_active: true, stream_type: type,
    stream_url: `https://media.example.com/live.${type === 'dash' ? 'mpd' : type}`,
  }], env, 'https://api.example.com');
  return rows[0].stream_url;
}

test('DASH manifest body and media headers have deadlines', async () => {
  const restore = withShortDeadlines();
  globalThis.fetch = async (_, { signal }) => stalledResponse(signal, 'application/dash+xml');
  try {
    const response = await worker.fetch(new Request(await protectedUrl('dash')), env);
    assert.equal(response.status, 504);
    globalThis.fetch = async (_, { signal }) => new Promise((_, reject) => {
      signal.addEventListener('abort', () => reject(new DOMException('Aborted', 'AbortError')), { once: true });
    });
    const headers = await worker.fetch(new Request(await protectedUrl('flv')), env);
    assert.equal(headers.status, 504);
  } finally { restore(); globalThis.fetch = originalFetch; }
});

test('continuous media survives past header deadline, preserves Range, and cancels with client', async () => {
  const restore = withShortDeadlines();
  let upstreamSignal;
  let streamController;
  globalThis.fetch = async (_, options) => {
    assert.equal(options.headers.get('Range'), 'bytes=0-1023');
    upstreamSignal = options.signal;
    return new Response(new ReadableStream({ start(controller) { streamController = controller; } }), {
      status: 206, headers: { 'Content-Type': 'video/x-flv', 'Content-Range': 'bytes 0-1023/*' },
    });
  };
  try {
    const client = new AbortController();
    const response = await worker.fetch(new Request(await protectedUrl('flv'), {
      headers: { Range: 'bytes=0-1023' }, signal: client.signal,
    }), env);
    // B3-20 idle timeout exists; continuous chunks keep it alive past
    // the (shortened) header deadline.
    for (let i = 0; i < 6; i++) { await pause(10); streamController.enqueue(new Uint8Array([9])); }
    assert.equal(upstreamSignal.aborted, false, 'healthy media body must have no fixed lifetime timer');
    streamController.enqueue(new Uint8Array([1, 2, 3]));
    const reader = response.body.getReader();
    let chunk; do { chunk = (await reader.read()).value; } while (chunk?.length === 1);
    assert.deepEqual(chunk, new Uint8Array([1, 2, 3]));
    assert.equal(response.headers.get('Content-Range'), 'bytes 0-1023/*');
    client.abort();
    assert.equal(upstreamSignal.aborted, true);
    await reader.cancel();
  } finally { restore(); globalThis.fetch = originalFetch; }
});

test('reachability marks first-chunk timeout, empty body, and body failure as failed', async () => {
  try {
    globalThis.fetch = async (_, { signal }) => stalledResponse(signal);
    const stalled = await probeStreamFirstChunk('https://media.example.com', { timeoutMs: 20 });
    assert.equal(stalled.status, 'failed');
    assert.equal(stalled.httpStatus, 200);
    assert.match(stalled.detail, /timed out/);
    globalThis.fetch = async () => new Response('');
    assert.equal((await probeStreamFirstChunk('https://media.example.com')).status, 'failed');
    globalThis.fetch = async () => new Response(new ReadableStream({
      start(controller) { controller.error(new Error('broken body')); },
    }));
    assert.equal((await probeStreamFirstChunk('https://media.example.com')).status, 'failed');
  } finally { globalThis.fetch = originalFetch; }
});

test('slow first media byte is measured; rejected protected upstream stays unknown', async () => {
  try {
    globalThis.fetch = async () => new Response(new ReadableStream({
      start(controller) { realTimeout(() => controller.enqueue(new Uint8Array([1])), 20); },
    }));
    const slow = await probeStreamFirstChunk('https://media.example.com', { slowMs: 5 });
    assert.equal(slow.status, 'slow');
    assert.ok(slow.latencyMs >= 5);
    globalThis.fetch = async () => new Response('', { status: 403 });
    assert.equal((await probeStreamFirstChunk('https://media.example.com')).status, 'unknown');
  } finally { globalThis.fetch = originalFetch; }
});

test('HTML pages, 3xx and no-response probes are unknown, never healthy/failed', async () => {
  try {
    globalThis.fetch = async () => new Response('<html>parked</html>',
      { headers: { 'Content-Type': 'text/html' } });
    assert.equal((await probeStreamFirstChunk('https://media.example.com/x.m3u8')).status, 'unknown');
    // Intentional WebView pages opt out with an explicit validator.
    assert.equal((await probeStreamFirstChunk('https://media.example.com/page',
      { validateFirstChunk: () => true })).status, 'healthy');
    globalThis.fetch = async () => new Response(null, { status: 304 });
    assert.equal((await probeStreamFirstChunk('https://media.example.com/x.m3u8')).status, 'unknown');
    globalThis.fetch = async () => { throw new TypeError('fetch failed'); };
    const network = await probeStreamFirstChunk('https://media.example.com/x.m3u8');
    assert.equal(network.status, 'unknown');
    assert.equal(network.httpStatus, 0);
    globalThis.fetch = async () => new Response('#EXTM3U\n#EXTINF:6\nseg.ts',
      { headers: { 'Content-Type': 'application/vnd.apple.mpegurl' } });
    assert.equal((await probeStreamFirstChunk('https://media.example.com/x.m3u8')).status, 'healthy');
  } finally { globalThis.fetch = originalFetch; }
});

test('manual and scheduled checks persist a stalled first byte as failed without disabling a line', async () => {
  const originalDeno = globalThis.Deno;
  const restore = withShortDeadlines();
  globalThis.Deno = { serve() {} };
  const sharedUrl = new URL('../supabase/functions/_shared/stream_probe.mjs', import.meta.url);
  globalThis.fetch = async (_, { signal }) => stalledResponse(signal);
  const updates = [];
  const client = {
    from(table) {
      assert.equal(table, 'stream_links');
      return { update(row) { updates.push(row); const q={eq(){return q;},then(r){r({});}}; return q; } };
    },
  };
  const line = { id: 'test-line', match_id: matchId, stream_url: 'https://media.example.com/live.mpd' };
  try {
    for (const [file, exportName] of [
      ['stream-health', 'checkLink'], ['football-score-sync', 'probeStreamLink'],
    ]) {
      let ts = readFileSync(new URL(`../supabase/functions/${file}/index.ts`, import.meta.url), 'utf8')
        .replace(/^import .*jsr:.*;\n/gm, '')
        .replace('"../_shared/stream_probe.mjs"', JSON.stringify(sharedUrl.href))
        .replace(/(['"])(\.\.\/_shared\/[^'"]+\.mjs)\1/g,(_,quote,path)=>JSON.stringify(new URL('../supabase/functions/'+path.replace(/^\.\.\//,''),import.meta.url).href));
      ts += `\nexport { ${exportName} };`;
      const mod = await import('data:text/javascript;base64,' + Buffer.from(stripTypeScriptTypes(ts)).toString('base64'));
      await mod[exportName](client, line);
    }
    assert.equal(updates.length, 2);
    for (const row of updates) {
      assert.equal(row.health_status, 'failed');
      assert.ok(row.health_latency_ms >= 20);
      assert.equal('is_active' in row, false, 'reachability failure must remain alert-only');
    }
  } finally { restore(); globalThis.fetch = originalFetch; globalThis.Deno = originalDeno; }
});

test('all four source providers skip Viewer probes without claiming healthy; default extraction probes', async () => {
  const originalDeno = globalThis.Deno;
  let handler;
  globalThis.Deno = { serve(fn) { handler = fn; }, env: { get: () => 'fixture' } };
  const sourceUrl = new URL('../supabase/functions/soco-links/index.ts', import.meta.url);
  const sharedUrl = new URL('../supabase/functions/_shared/stream_probe.mjs', import.meta.url);
  let ts = readFileSync(sourceUrl, 'utf8').replace(/^import .*jsr:.*;\n/gm, '');
  ts = `const createClient = () => ({ rpc: () => ({ abortSignal: async () => ({ data: { match_valid: false } }) }) });\n${ts}`;
  ts = ts.replace('"../_shared/stream_probe.mjs"', JSON.stringify(sharedUrl.href))
    .replace('"../_shared/website_sources.mjs"', JSON.stringify(new URL('../supabase/functions/_shared/website_sources.mjs', import.meta.url).href))
    .replace('"../_shared/source_match_rows.mjs"', JSON.stringify(new URL('../supabase/functions/_shared/source_match_rows.mjs', import.meta.url).href))
    .replace('"../_shared/football_names.mjs"', JSON.stringify(new URL('../supabase/functions/_shared/football_names.mjs', import.meta.url).href))
    .replace("'../_shared/yyzb_schedule.mjs'", JSON.stringify(new URL('../supabase/functions/_shared/yyzb_schedule.mjs', import.meta.url).href))
    .replace("'../_shared/fawa_schedule_time.mjs'", JSON.stringify(new URL('../supabase/functions/_shared/fawa_schedule_time.mjs', import.meta.url).href))
    .replace("'../_shared/fawa_catalog.mjs'", JSON.stringify(new URL('../supabase/functions/_shared/fawa_catalog.mjs', import.meta.url).href))
    .replace("'../_shared/football_highlights.mjs'", JSON.stringify(new URL('../supabase/functions/_shared/football_highlights.mjs', import.meta.url).href))
    .replace(/(['"])(\.\.\/_shared\/[^'"]+\.mjs)\1/g, (_, quote, path) =>
      JSON.stringify(new URL(path, sourceUrl).href));
  try {
    await import('data:text/javascript;base64,' + Buffer.from(stripTypeScriptTypes(ts)).toString('base64'));
    let probeCalls = 0;
    globalThis.fetch = async url => {
      const host = new URL(url).host;
      if (host === 'media.example.com') { probeCalls++; return new Response('#EXTM3U\nsegment.ts\n'); }
      if (host.includes('fawanews.')) return new Response('<video src="https://media.example.com/live.m3u8"></video>');
      if (host === 'api.cltvlv.com') return Response.json({ code: '0000', data: {
        game: { matchId: 'room1', sportId: 1, videoUrl: 'https://media.example.com/live.m3u8' },
      } });
      return Response.json({ data: { stream: { m3u8: 'https://media.example.com/live.m3u8' } } });
    };
    for (const provider of ['soco', 'yyzb', 'fawa', 'cola']) {
      const body = { source: provider, action: 'streams', viewer_public: true,
        room_num: 'room1', page_url: 'http://www.fawanews.sc/game.html', skip_probe: true };
      const response = await handler(new Request('https://backend.example.com/soco-links', {
        method: 'POST', headers: { 'X-NCA-Playback-Gateway': 'fixture-gateway' }, body: JSON.stringify(body),
      }));
      assert.equal(response.status, 200, provider);
      const payload = await response.json();
      assert.ok(payload.lines.length, provider);
      assert.equal(probeCalls, 0, provider + ' must not wait for media probes');
      assert.equal(payload.lines[0].health_status, 'unknown');
      assert.equal(payload.lines[0].checked_at, null);
      delete body.skip_probe;
      const checked = await handler(new Request('https://backend.example.com/soco-links', {
        method: 'POST', headers: { 'X-NCA-Playback-Gateway': 'fixture-gateway' }, body: JSON.stringify(body),
      }));
      assert.equal((await checked.json()).lines[0].health_status, 'healthy', provider);
      assert.ok(probeCalls > 0);
      probeCalls = 0;
    }
  } finally { globalThis.fetch = originalFetch; globalThis.Deno = originalDeno; }
});
