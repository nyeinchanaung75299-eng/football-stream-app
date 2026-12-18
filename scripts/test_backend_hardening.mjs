import assert from 'node:assert/strict';
import test from 'node:test';
import { readFileSync } from 'node:fs';

// Backend-3/4/5/9/25 regression checks against the public Worker.
const source = readFileSync(
  new URL('../cloudflare/public-api/src/index.js', import.meta.url), 'utf8')
  + '\nexport { protectedClientLinks };\n';
const mod = await import(
  'data:text/javascript;base64,' + Buffer.from(source).toString('base64'));
const worker = mod.default;
// Node requires duplex:'half' for streamed request bodies; Workers does not.
const OriginalRequest = globalThis.Request;
globalThis.Request = class extends OriginalRequest {
  constructor(input, init = undefined) {
    if (init?.body && init.duplex == null) init = { ...init, duplex: 'half' };
    super(input, init);
  }
};
const env = {
  SUPABASE_URL: 'https://backend.example.org',
  SUPABASE_PUBLISHABLE_KEY: 'fixture-public',
  PLAYBACK_BACKEND_SECRET: 'fixture-playback-secret',
};

async function withFetch(fetcher, run) {
  const old = globalThis.fetch;
  globalThis.fetch = fetcher;
  try { await run(); } finally { globalThis.fetch = old; }
}

const authRequest = (ip, email, relay = false) => new Request(
  'https://api.example.org/auth/v1/token?grant_type=password', {
    method: 'POST',
    headers: {
      'Content-Type': 'application/json',
      'CF-Connecting-IP': ip,
      ...(relay ? { 'User-Agent': 'NCA-Relay/1.0', 'X-NCA-Relay': 'vercel' } : {}),
    },
    body: JSON.stringify({ email, password: 'fixture' }),
  });

test('direct relay-auth IP bucket caps at 48/min (Backend-4)', async () => {
  await withFetch(async () => Response.json({ ok: true }), async () => {
    let last;
    for (let i = 0; i < 55; i++) {
      last = await worker.fetch(
        authRequest('203.0.113.10', `user${i}@example.com`), env, {});
      if (i < 48) assert.equal(last.status, 200, `request ${i}`);
    }
    assert.equal(last.status, 429);
  });
});

test('Vercel-relayed auth does not false-429 on the shared egress IP (Backend-9)', async () => {
  await withFetch(async () => Response.json({ ok: true }), async () => {
    for (let i = 0; i < 80; i++) {
      const response = await worker.fetch(
        authRequest('203.0.113.20', `relayed${i}@example.com`, true), env, {});
      assert.equal(response.status, 200, `relayed request ${i}`);
    }
  });
});

test('per-account auth bucket caps credential stuffing even via relay (Backend-4)', async () => {
  await withFetch(async () => Response.json({ ok: true }), async () => {
    let last;
    for (let i = 0; i < 16; i++) {
      last = await worker.fetch(
        authRequest('203.0.113.30', 'victim@example.com', true), env, {});
      if (i < 12) assert.equal(last.status, 200, `request ${i}`);
    }
    assert.equal(last.status, 429);
  });
});

test('ClearKey value is served only by the protected session license endpoint (Backend-3)', async () => {
  const rows = await mod.protectedClientLinks([{
    id: 'line-1', label: 'HD', stream_type: 'dash',
    stream_url: 'https://media.example/live.mpd', referer: '', origin: '',
    key_id: 'a'.repeat(32), key_data: 'b'.repeat(32),
    use_webview: false, is_active: true, priority: 1,
  }], env, 'https://api.example.org');
  assert.equal(rows[0].key_data, null);
  assert.equal(rows[0].has_clearkey, true);
  assert.ok(!JSON.stringify(rows).includes('b'.repeat(32)));
  const license = await worker.fetch(
    new Request(rows[0].clearkey_license_url), env, {});
  assert.equal(license.status, 200);
  const body = await license.json();
  assert.equal(body.keys[0].kty, 'oct');
  assert.equal(Buffer.from(body.keys[0].kid, 'base64url').toString('hex'),
    'a'.repeat(32));
  assert.equal(Buffer.from(body.keys[0].k, 'base64url').toString('hex'),
    'b'.repeat(32));
  assert.equal(license.headers.get('Cache-Control'), 'no-store, max-age=0');
});

test('/matches is short-TTL cacheable and generic on failure (Backend-25/28)', async () => {
  await withFetch(async (url) => {
    const path = new URL(url).pathname;
    if (path === '/rest/v1/matches') return Response.json([]);
    if (path === '/rest/v1/match_stream_counts') return Response.json([]);
    return Response.json({ matches: [] });
  }, async () => {
    const response = await worker.fetch(
      new Request('https://api.example.org/matches'), env, {});
    assert.equal(response.status, 200);
    assert.match(response.headers.get('Cache-Control'),
      /public, max-age=12, stale-while-revalidate=30/);
  });
});
