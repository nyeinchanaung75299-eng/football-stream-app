import assert from 'node:assert/strict';
import test from 'node:test';
import { readFileSync } from 'node:fs';
import { GET as proxyGet, POST as proxyPost } from '../vercel/network-backup/api/proxy.js';
import { publicSourceUrlStrict } from '../supabase/functions/_shared/public_source_media.mjs';
import { publicSourceUrlMedia } from '../supabase/functions/_shared/darkbyte_catalog.mjs';
import { refreshSocoSnapshot } from '../cloudflare/public-api/src/soco_snapshot.mjs';
import { verifyAdminSession } from '../supabase/functions/_shared/admin_session.mjs';

async function withFetch(fetcher, run) {
  const old = globalThis.fetch;
  globalThis.fetch = fetcher;
  try { await run(); } finally { globalThis.fetch = old; }
}

// B3-01: dot-segment route cannot be classified as storage, run as auth.
test('vercel proxy rejects dot-segment routes (B3-01)', async () => {
  let calls = 0;
  await withFetch(async () => { calls++; return Response.json({ ok: true }); }, async () => {
    for (const route of [
      'storage/v1/../auth/v1/token?grant_type=password',
      'storage/v1/%2e%2e/auth/v1/token',
      'matches/../channels',
      'auth/v1/./token',
    ]) {
      const response = await proxyPost(new Request(
        'https://backup.example/api/proxy?route=' + encodeURIComponent(route),
        { method: 'POST', body: '{}' }));
      assert.equal(response.status, 400, route);
    }
    assert.equal(calls, 0);
  });
});

// B3-06: arbitrary query params do not reach upstream / bust cache.
test('vercel proxy strips cache-pollution params (B3-06)', async () => {
  const seen = [];
  await withFetch(async (url) => { seen.push(String(url)); return Response.json({ ok: true }); }, async () => {
    const response = await proxyGet(new Request(
      'https://backup.example/tv-schedule?date=2026-99-99&days=5&evil=1&fresh=yes'));
    assert.equal(response.status, 200);
    await response.body.cancel();
    const upstream = new URL(seen[0]);
    assert.equal(upstream.searchParams.has('evil'), false);
    assert.equal(upstream.searchParams.has('date'), false);
    assert.equal(upstream.searchParams.has('days'), false);
    assert.equal(upstream.searchParams.has('fresh'), false);
  });
});

const workerSource = readFileSync(
  new URL('../cloudflare/public-api/src/index.js', import.meta.url), 'utf8');
const worker = (await import(
  'data:text/javascript;base64,' + Buffer.from(workerSource).toString('base64'))).default;
const env = {
  SUPABASE_URL: 'https://backend.example.org',
  SUPABASE_PUBLISHABLE_KEY: 'fixture-public',
  PLAYBACK_BACKEND_SECRET: 'fixture-gateway-secret',
  RELAY_SIGNING_SECRET: 'fixture-relay-secret',
};

// B3-04: invalid tokens are shape-checked / negative-cached, 410 not 500.
test('worker rejects invalid playback tokens cheaply (B3-04)', async () => {
  const short = await worker.fetch(
    new Request('https://api.example.org/p/abc'), env, {});
  assert.equal(short.status, 410);
  const garbage = 'A'.repeat(120);
  for (let i = 0; i < 3; i++) {
    const response = await worker.fetch(
      new Request('https://api.example.org/p/' + garbage, {
        headers: { 'CF-Connecting-IP': '203.0.113.99' },
      }), env, {});
    assert.equal(response.status, 410);
  }
});

// B3-50: HEAD metadata + unknown route no-store + scoped OPTIONS.
test('worker HEAD/OPTIONS/no-store behaviour (B3-50)', async () => {
  const head = await worker.fetch(
    new Request('https://api.example.org/health', { method: 'HEAD' }), env, {});
  assert.equal(head.status, 200);
  assert.equal(await head.text(), '');
  const unknown = await worker.fetch(
    new Request('https://api.example.org/nope'), env, {});
  assert.equal(unknown.status, 404);
  assert.match(unknown.headers.get('Cache-Control') || '', /no-store/);
  const options = await worker.fetch(
    new Request('https://api.example.org/nope', { method: 'OPTIONS' }), env, {});
  assert.equal(options.status, 404);
});

// B3-05: unsigned relay claim does not bypass playback IP counting is
// covered by code path (signedRelayClientIp gate); assert spoofed relay
// headers alone do not grant a larger auth bucket when signing is set.
test('unsigned relay claim gains no bucket widening (B3-05)', async () => {
  await withFetch(async () => Response.json({ ok: true }), async () => {
    let last;
    for (let i = 0; i < 55; i++) {
      last = await worker.fetch(new Request(
        'https://api.example.org/auth/v1/token?grant_type=password', {
          method: 'POST',
          headers: {
            'Content-Type': 'application/json',
            'CF-Connecting-IP': '203.0.113.55',
            'User-Agent': 'NCA-Relay/1.0',
            'X-NCA-Relay': 'vercel',
          },
          body: JSON.stringify({ email: `spoof${i}@example.com`, password: 'x' }),
        }), env, {});
    }
    assert.equal(last.status, 429);
  });
});

// B3-07: Soco KV puts bounded under provider failure.
test('soco snapshot KV puts bounded on failure (B3-07)', async () => {
  const values = new Map();
  let puts = 0;
  const e = {
    SOURCE_SNAPSHOTS: {
      get: async (k, type) => {
        const v = values.get(k);
        return type === 'json' && v ? JSON.parse(v) : v ?? null;
      },
      put: async (k, v) => { puts++; values.set(k, v); },
    },
    BROWSER: {
      quickAction: async () => Response.json({
        success: true,
        result: '<pre>matches({"code":200,"data":[]})</pre>',
      }),
    },
  };
  const now = Date.now();
  const result = await refreshSocoSnapshot(e, {
    now, fetcher: async () => new Response('', { status: 502 }),
  });
  assert.equal(result.ok, true);
  assert.ok(puts <= 2, `puts=${puts}`);
  assert.ok(result.kv_puts <= 2);
});

// B3-39: validator policies are explicit and distinct.
test('publicSourceUrl policies (B3-39)', () => {
  assert.equal(typeof publicSourceUrlStrict('https://example.com/a.m3u8'), 'string');
  assert.equal(publicSourceUrlStrict('https://example.com:8080/a.m3u8'), null);
  assert.equal(publicSourceUrlStrict('https://media.example/a.m3u8'), null);
  assert.equal(publicSourceUrlStrict('https://media.lan/a.m3u8'), null);
  const media = publicSourceUrlMedia('https://example.com:8080/a.m3u8');
  assert.ok(media instanceof URL);
  assert.equal(publicSourceUrlMedia('https://203.0.113.9/a.m3u8'), null);
  assert.equal(publicSourceUrlMedia('https://10.0.0.9/a.m3u8'), null);
});

// B3-47: JWT actor extraction works for every base64url payload length.
test('admin session actor extraction padding (B3-47)', async () => {
  const sub = '123e4567-e89b-12d3-a456-426614174000';
  for (let pad = 0; pad < 6; pad++) {
    const payload = Buffer.from(JSON.stringify({ sub, pad: 'x'.repeat(pad) }))
      .toString('base64url');
    const token = `header.${payload}.signature`;
    const result = await verifyAdminSession({
      authorization: 'Bearer ' + token,
      base: 'https://backend.example.org',
      key: 'fixture',
      fetcher: async () => Response.json('admin'),
    });
    assert.equal(result.ok, true);
    assert.equal(result.actorId, sub, `pad=${pad}`);
  }
});
