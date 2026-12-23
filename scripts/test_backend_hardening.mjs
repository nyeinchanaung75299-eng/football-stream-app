import assert from 'node:assert/strict';
import test from 'node:test';
import { readFileSync } from 'node:fs';

// Backend-3/4/5/9/25 regression checks against the public Worker.
const source = readFileSync(
  new URL('../cloudflare/public-api/src/index.js', import.meta.url), 'utf8')
  + '\nexport { protectedClientLinks, playbackNetwork, playbackNetworkMatches, signedRelayClientIp };\n';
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
    stream_url: 'https://media.example.com/live.mpd', referer: '', origin: '',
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

test('ClearKey license honours the playback network bind (item 20)', async () => {
  const mint = new Request('https://api.example.org/matches/x/streams',
    { headers: { 'CF-Connecting-IP': '203.0.113.10' } });
  const rows = await mod.protectedClientLinks([{
    id: 'line-bind', label: 'HD', stream_type: 'dash',
    stream_url: 'https://media.example.com/live.mpd', referer: '', origin: '',
    key_id: 'a'.repeat(32), key_data: 'b'.repeat(32),
    use_webview: false, is_active: true, priority: 1,
  }], env, 'https://api.example.org', mint);
  const licenseUrl = rows[0].clearkey_license_url;
  const sameNet = await worker.fetch(new Request(licenseUrl,
    { headers: { 'CF-Connecting-IP': '203.0.113.99' } }),
    { ...env, PLAYBACK_BIND_IP: '1' }, {});
  assert.equal(sameNet.status, 200, 'same /24 passes the hard bind');
  const otherNetHard = await worker.fetch(new Request(licenseUrl,
    { headers: { 'CF-Connecting-IP': '198.51.100.10' } }),
    { ...env, PLAYBACK_BIND_IP: '1' }, {});
  assert.equal(otherNetHard.status, 403, 'license must not bypass the bind');
  const otherNetSoft = await worker.fetch(new Request(licenseUrl,
    { headers: { 'CF-Connecting-IP': '198.51.100.10' } }), env, {});
  assert.equal(otherNetSoft.status, 200, 'soft bind keeps carrier rotation working');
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
      /public, max-age=12, s-maxage=12, stale-while-revalidate=30, stale-if-error=120/);
  });
});

test('secret failures alert at thresholds without leaking values (Backend-13)', async () => {
  const { noteSecretFailure, secretAttemptAllowed } = await import(
    '../supabase/functions/_shared/secret_compare.mjs');
  const req = new Request('https://fn.example/', {
    headers: { 'cf-connecting-ip': '203.0.113.99' } });
  const logged = [];
  const oldError = console.error;
  console.error = (line) => logged.push(String(line));
  try {
    for (let i = 1; i <= 30; i++) {
      assert.equal(noteSecretFailure('test-scope', req), i);
    }
  } finally {
    console.error = oldError;
  }
  assert.equal(logged.length, 2);
  assert.ok(/secret_failure_threshold/.test(logged[0]));
  assert.ok(!logged.join(' ').includes('203.0.113.99'));
  assert.equal(secretAttemptAllowed('test-scope', req), false);
});

test('follow-up migration scopes read RPCs, leases maintenance, hashes FCM tokens (Backend-14/22/30)', () => {
  const migration = readFileSync(new URL(
    '../supabase/migrations/20261219050000_partial_backend_followup.sql',
    import.meta.url), 'utf8');
  for (const rpc of [
    'get_stream_links_for_gateway', 'get_stream_metadata_for_gateway',
    'get_channel_metadata_for_gateway', 'get_repository_metadata_for_gateway',
    'get_repository_catalog_page_for_gateway', 'get_viewer_combat_for_gateway',
  ]) assert.ok(migration.includes(rpc), rpc);
  assert.ok(/gateway_secret_ok\(p_secret, ''read''\)/.test(migration));
  assert.ok(/claim_maintenance_lease/.test(migration));
  assert.ok(/grant execute on function public\.claim_maintenance_lease\(text, uuid, integer\)\s+to service_role/.test(migration));
  assert.ok(/token_hash/.test(migration));
  assert.ok(/pgp_sym_encrypt/.test(migration));
  assert.ok(/nca_fcm_token_key/.test(migration));
  // No service-role key material and no seeded secret values in the repo.
  assert.ok(!/service_role_key|SUPABASE_SERVICE_ROLE_KEY\s*=/.test(migration));
  const scoreSync = readFileSync(new URL(
    '../supabase/functions/football-score-sync/index.ts', import.meta.url), 'utf8');
  assert.ok(/claim_maintenance_lease/.test(scoreSync));
  assert.ok(/release_maintenance_lease/.test(scoreSync));
});

test('#40 legacy ClearKey inline rollback is closed even if env set', async () => {
  const rows = await mod.protectedClientLinks([{
    id: 'line-legacy', label: 'HD', stream_type: 'dash',
    stream_url: 'https://media.example.com/live.mpd', referer: '', origin: '',
    key_id: 'a'.repeat(32), key_data: 'b'.repeat(32),
    use_webview: false, is_active: true, priority: 1,
  }], { ...env, LEGACY_CLEARKEY_INLINE: '1' }, 'https://api.example.org');
  assert.equal(rows[0].key_data, null);
  assert.ok(rows[0].clearkey_license_url);
});

test('#20 IPv6 /64 bind expands :: and hard mode fails closed on unknown IP', async () => {
  const mint = new Request('https://api.example.org/matches/x/streams',
    { headers: { 'CF-Connecting-IP': '2001:db8:1:2::10' } });
  const rows = await mod.protectedClientLinks([{
    id: 'line-v6', label: 'HD', stream_type: 'dash',
    stream_url: 'https://media.example.com/live.mpd', referer: '', origin: '',
    key_id: 'a'.repeat(32), key_data: 'b'.repeat(32),
    use_webview: false, is_active: true, priority: 1,
  }], env, 'https://api.example.org', mint);
  const url = rows[0].clearkey_license_url;
  const hard = { ...env, PLAYBACK_BIND_IP: '1' };
  const same = await worker.fetch(new Request(url,
    { headers: { 'CF-Connecting-IP': '2001:0db8:0001:0002:ffff::99' } }), hard, {});
  assert.equal(same.status, 200, 'same /64 in expanded form passes');
  const unknown = await worker.fetch(new Request(url), hard, {});
  assert.equal(unknown.status, 403, 'unknown network must not bypass hard bind');
  const unknownSoft = await worker.fetch(new Request(url), env, {});
  assert.equal(unknownSoft.status, 200, 'soft bind keeps old clients working');
});

test('#74 legacy session decrypt ends by default once dedicated secret set', async () => {
  const rows = await mod.protectedClientLinks([{
    id: 'line-legacy-session', label: 'HD', stream_type: 'dash',
    stream_url: 'https://media.example.com/live.mpd', referer: '', origin: '',
    key_id: 'a'.repeat(32), key_data: 'b'.repeat(32),
    use_webview: false, is_active: true, priority: 1,
  }], env, 'https://api.example.org');
  const url = rows[0].clearkey_license_url;
  const dedicated = { ...env, PLAYBACK_SESSION_SECRET: 'dedicated-fixture' };
  assert.equal((await worker.fetch(new Request(url), dedicated, {})).status,
    410, 'legacy-minted session rejected after dedicated secret set');
  assert.equal((await worker.fetch(new Request(url),
    { ...dedicated, PLAYBACK_SESSION_LEGACY_DECRYPT: '1' }, {})).status,
    200, 'explicit grace window still opens legacy sessions');
});

test('#74 signed relay v2 verifies once per request, replay and v1 rejected', async () => {
  const { createHmac } = await import('node:crypto');
  const relayEnv = { ...env, RELAY_SIGNING_SECRET: 'relay-fixture',
    PLAYBACK_BIND_IP: '1' };
  const mint = new Request('https://api.example.org/matches/x/streams',
    { headers: { 'CF-Connecting-IP': '203.0.113.10' } });
  const rows = await mod.protectedClientLinks([{
    id: 'line-relay', label: 'HD', stream_type: 'dash',
    stream_url: 'https://media.example.com/live.mpd', referer: '', origin: '',
    key_id: 'a'.repeat(32), key_data: 'b'.repeat(32),
    use_webview: false, is_active: true, priority: 1,
  }], relayEnv, 'https://api.example.org', mint);
  const url = rows[0].clearkey_license_url;
  const path = new URL(url).pathname;
  const signed = (nonce) => {
    const ts = String(Math.floor(Date.now() / 1000));
    const sig = createHmac('sha256', 'relay-fixture')
      .update(['v2', 'GET', path, '203.0.113.10', ts, nonce].join('.'))
      .digest('hex');
    return new Request(url, { headers: {
      'CF-Connecting-IP': '198.51.100.1', 'User-Agent': 'NCA-Relay/1.0',
      'X-NCA-Relay': 'vercel', 'X-NCA-Relay-Client-IP': '203.0.113.10',
      'X-NCA-Relay-Ts': ts, 'X-NCA-Relay-Nonce': nonce,
      'X-NCA-Relay-Signature': sig } });
  };
  assert.equal((await worker.fetch(signed('a'.repeat(24)), relayEnv, {})).status,
    200, 'v2 signed relay IP satisfies the hard bind');
  assert.equal((await worker.fetch(signed('a'.repeat(24)), relayEnv, {})).status,
    403, 'nonce replay across requests is rejected');
  const ts = String(Math.floor(Date.now() / 1000));
  const v1 = new Request(url, { headers: {
    'CF-Connecting-IP': '198.51.100.1', 'User-Agent': 'NCA-Relay/1.0',
    'X-NCA-Relay': 'vercel', 'X-NCA-Relay-Client-IP': '203.0.113.10',
    'X-NCA-Relay-Ts': ts,
    'X-NCA-Relay-Signature': createHmac('sha256', 'relay-fixture')
      .update('203.0.113.10.' + ts).digest('hex') } });
  assert.equal((await worker.fetch(v1, relayEnv, {})).status, 403,
    'legacy v1 relay signature closed by default');
  assert.equal((await worker.fetch(v1.clone(),
    { ...relayEnv, RELAY_LEGACY_SIGNATURE: '1' }, {})).status, 200,
    'explicit rollback flag reopens v1');
});

test('playback network bind: IPv6 /64, mapped IPv4, legacy v1 hash (B3-19)', async () => {
  // Same /64 in different compression/host forms is one network.
  assert.equal(mod.playbackNetwork('2001:db8:1:2::1'),
    mod.playbackNetwork('2001:0db8:0001:0002:ffff::99'));
  assert.notEqual(mod.playbackNetwork('2001:db8:1:2::1'),
    mod.playbackNetwork('2001:db8:1:3::1'));
  assert.equal(mod.playbackNetwork('::ffff:203.0.113.10'),
    mod.playbackNetwork('203.0.113.99'));
  assert.equal(mod.playbackNetwork('999.0.113.10'), '');
  assert.equal(mod.playbackNetwork('2001:db8:::1'), '');
  // A v1 (unsalted, pre-deploy) session hash still matches its network
  // and only its network, so hard bind does not 403 in-flight tokens.
  const legacyDigest = await crypto.subtle.digest('SHA-256',
    new TextEncoder().encode('playback-network-v1:203.0.113.0/24'));
  const legacy = Buffer.from(legacyDigest).toString('base64url').slice(0, 22);
  const same = new Request('https://api.example.org/p/x',
    { headers: { 'CF-Connecting-IP': '203.0.113.55' } });
  const other = new Request('https://api.example.org/p/x',
    { headers: { 'CF-Connecting-IP': '198.51.100.55' } });
  assert.equal(await mod.playbackNetworkMatches(same, env, legacy), true);
  assert.equal(await mod.playbackNetworkMatches(other, env, legacy), false);
  // IPv6 mint/playback through the license endpoint under hard bind.
  const mint6 = new Request('https://api.example.org/matches/x/streams',
    { headers: { 'CF-Connecting-IP': '2001:db8:1:2::1' } });
  const rows = await mod.protectedClientLinks([{
    id: 'line-bind6', label: 'HD', stream_type: 'dash',
    stream_url: 'https://media.example.com/live.mpd', referer: '', origin: '',
    key_id: 'a'.repeat(32), key_data: 'b'.repeat(32),
    use_webview: false, is_active: true, priority: 1,
  }], env, 'https://api.example.org', mint6);
  const same64 = await worker.fetch(new Request(rows[0].clearkey_license_url,
    { headers: { 'CF-Connecting-IP': '2001:db8:1:2:ffff::99' } }),
    { ...env, PLAYBACK_BIND_IP: '1' }, {});
  assert.equal(same64.status, 200, 'same IPv6 /64 passes the hard bind');
});

test('signed relay IP verifies once per request, nonce still single-use', async () => {
  const relayEnv = { ...env, RELAY_SIGNING_SECRET: 'relay-fixture-secret' };
  const ts = String(Math.floor(Date.now() / 1000));
  const nonce = 'b'.repeat(24); // distinct from the #74 test nonce above
  const path = '/matches/x/streams';
  const key = await crypto.subtle.importKey('raw',
    new TextEncoder().encode('relay-fixture-secret'),
    { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  const mac = await crypto.subtle.sign('HMAC', key, new TextEncoder().encode(
    ['v2', 'GET', path, '203.0.113.10', ts, nonce].join('.')));
  const signature = Buffer.from(mac).toString('hex');
  const make = () => new Request('https://api.example.org' + path, {
    headers: {
      'User-Agent': 'NCA-Relay/1.0', 'X-NCA-Relay': 'vercel',
      'X-NCA-Relay-Client-IP': '203.0.113.10', 'X-NCA-Relay-Ts': ts,
      'X-NCA-Relay-Nonce': nonce, 'X-NCA-Relay-Signature': signature,
      'CF-Connecting-IP': '192.0.2.1',
    },
  });
  const request = make();
  assert.equal(await mod.signedRelayClientIp(request, relayEnv), '203.0.113.10');
  assert.equal(await mod.signedRelayClientIp(request, relayEnv), '203.0.113.10',
    'second lookup in the same request must not eat its own nonce');
  assert.equal(await mod.signedRelayClientIp(make(), relayEnv), null,
    'a different request replaying the nonce is still rejected');
});

test('relay v3 signature binds canonical query, no v2 fallback (W2-13)', async () => {
  const { createHash } = await import('node:crypto');
  const relayEnv = { ...env, RELAY_SIGNING_SECRET: 'relay-fixture-secret' };
  const ts = String(Math.floor(Date.now() / 1000));
  const key = await crypto.subtle.importKey('raw',
    new TextEncoder().encode('relay-fixture-secret'),
    { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  const sign = async (parts) => Buffer.from(await crypto.subtle.sign(
    'HMAC', key, new TextEncoder().encode(parts.join('.')))).toString('hex');
  const queryHash = createHash('sha256')
    .update('fresh=1&query=a%20b').digest('hex');
  const make = async (nonce, url) => new Request(url, { headers: {
    'User-Agent': 'NCA-Relay/1.0', 'X-NCA-Relay': 'vercel',
    'X-NCA-Relay-Client-IP': '203.0.113.10', 'X-NCA-Relay-Ts': ts,
    'X-NCA-Relay-Nonce': nonce, 'CF-Connecting-IP': '192.0.2.1',
    'X-NCA-Relay-Signature': await sign(
      ['v2', 'GET', '/highlights', '203.0.113.10', ts, nonce]),
    'X-NCA-Relay-Signature-V3': await sign(
      ['v3', 'GET', '/highlights', queryHash, '203.0.113.10', ts, nonce]),
  } });
  // Param order/spelling canonicalised: query=a+b&fresh=1 verifies.
  assert.equal(await mod.signedRelayClientIp(
    await make('c'.repeat(24),
      'https://api.example.org/highlights?query=a+b&fresh=1'), relayEnv),
    '203.0.113.10');
  // Tampered query: v3 fails and valid v2 must not rescue it.
  assert.equal(await mod.signedRelayClientIp(
    await make('d'.repeat(24),
      'https://api.example.org/highlights?query=evil&fresh=1'), relayEnv),
    null);
});

test('gateway legacy migration guards the dual-accept endgame (B3-03)', () => {
  const migration = readFileSync(new URL(
    '../supabase/migrations/20261222140000_partial_backend_gateway_legacy.sql',
    import.meta.url), 'utf8');
  // Unknown scopes rejected; scoped name/scope must agree.
  assert.ok(/p_scope in \('read', 'write'\)/.test(migration));
  assert.ok(/s\.name = 'cloudflare_playback_' \|\| p_scope/.test(migration));
  assert.ok(/s\.scope is null or s\.scope = p_scope/.test(migration));
  // Status RPC never exposes hashes and is service-role only.
  assert.ok(/gateway_secret_status/.test(migration));
  assert.ok(!/secret_hash/.test(
    migration.split('gateway_secret_status')[1].split('set_gateway_legacy_deadline')[0]));
  // Deadline refuses until scoped rows exist; nothing deleted/expired here.
  assert.ok(/Seed unexpired read and write gateway rows/.test(migration));
  assert.ok(/interval '1 hour'/.test(migration));
  assert.ok(!/delete from private\.gateway_secrets/i.test(migration));
  assert.ok(/grant execute on function public\.set_gateway_legacy_deadline\(timestamptz\)\s*\n\s*to service_role/.test(migration));
});
