import assert from 'node:assert/strict';
import { readFileSync, readdirSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import test from 'node:test';

test('Viewer notifications verify Admins and only dispatch valid, new campaigns', async () => {
  const originalDeno = globalThis.Deno, originalFetch = globalThis.fetch;
  const actor = '7dc6bb02-3e0e-4836-91d1-2cc72e4f453b';
  const requestId = 'dfaeba78-2057-433e-81b4-acfaf64b26d2';
  let handler, auth = false, configured = false, fetches = 0;
  let existing = true, sent;
  const leases = new Set();
  globalThis.Deno = {
    env: { get: (key) => key !== 'NCA_FCM_SERVICE_ACCOUNT_JSON' ? 'test-env'
        : configured ? JSON.stringify({
          project_id: 'nca-admin', client_email: 'test@example.invalid', private_key: 'unused',
        }) : undefined },
    serve: (fn) => { handler = fn; },
  };
  globalThis.__ncaNotificationTestClient = (base, key, options) => options?.global
    ? { rpc: (action) => {
        assert.equal(action, 'nca_admin_profile_id');
        return { abortSignal: async () => ({ data: auth ? actor : null, error: null }) };
      } }
    : {
      rpc: (action, args) => {
        // Maintenance leases behave like the DB: a held name cannot be
        // claimed again until released (content-dedupe regression).
        const leaseResult = action === 'claim_maintenance_lease'
          ? (leases.has(args.p_name) ? { data: false, error: null }
             : (leases.add(args.p_name), { data: true, error: null }))
          : action === 'release_maintenance_lease'
            ? (leases.delete(args.p_name), { data: true, error: null }) : null;
        const result = leaseResult ??
          (assert.equal(action, 'viewer_push_audience'),
             { data: { count: 1, test_token: 'device-token' }, error: null });
        return {
          abortSignal: async () => result,
          then: (resolve, reject) => Promise.resolve(result).then(resolve, reject),
        };
      },
      from: (name) => {
        assert.equal(name, 'viewer_notification_campaigns');
        const filters = [];
        const query = {
          select: () => query,
          eq: (key, value) => { filters.push([key, value]); return query; },
          maybeSingle: async () => {
            assert.equal(filters[0][0], 'id'); assert.match(filters[0][1], /^[0-9a-f-]{36}$/);
            return { data: existing
              ? { state: 'accepted', actor_id: actor, created_at: new Date().toISOString() }
              : null, error: null };
          },
        };
        return {
          ...query,
          insert: async () => ({}),
          update: ({ state }) => {
            assert.equal(state, 'accepted');
            return { eq: async () => ({}) };
          },
        };
      },
    };
  globalThis.fetch = async (url, options) => {
    if (String(url).includes('/rest/v1/rpc/check_source_match_admin_session'))
      return Response.json(auth ? 'admin' : 'forbidden');
    fetches++;
    if (url === 'https://oauth2.googleapis.com/token') {
      return Response.json({ access_token: 'fixture-oauth-token' });
    }
    assert.equal(url, 'https://fcm.googleapis.com/v1/projects/nca-admin/messages:send');
    sent = JSON.parse(options.body).message;
    return Response.json({ name: 'fixture-message' });
  };
  try {
    const shared = ['limited_body.mjs', 'admin_firebase_identity.mjs', 'admin_session.mjs', 'rate_limit.mjs']
      .map(name => readFileSync(new URL('../supabase/functions/_shared/' + name, import.meta.url), 'utf8')
        .replace(/^import .+\r?\n/gm, '')
        .replace(/^export \{[^}]*\};?\r?\n/gm, '')
        .replace(/^export /gm, ''))
      .join('\n')
      .replace('const PROFILE_ID =', 'const FIREBASE_PROFILE_ID =')
      .replaceAll('PROFILE_ID.test', 'FIREBASE_PROFILE_ID.test');
    const source = shared + '\n' + readFileSync(new URL('../supabase/functions/viewer-notify/index.ts', import.meta.url), 'utf8')
      .replace(/^import .+\r?\n/gm, '');
    const fixture = `
      const createClient = globalThis.__ncaNotificationTestClient;
      const importPKCS8 = async () => 'fixture-key';
      class SignJWT {
        setProtectedHeader() { return this; }
        setIssuer() { return this; }
        setAudience() { return this; }
        setIssuedAt() { return this; }
        setExpirationTime() { return this; }
        async sign() { return 'fixture-assertion'; }
      }
    ` + source;
    await import('data:text/javascript;base64,' + Buffer.from(stripTypeScriptTypes(fixture)).toString('base64'));
    const request = (extra = {}) => new Request('https://fixture.invalid/notify', {
      method: 'POST', headers: { Authorization: 'Bearer ' + ('header.' + Buffer.from(JSON.stringify({ sub: actor })).toString('base64url') + '.signature') },
      body: JSON.stringify({ id: requestId, title: 'NCA', body: 'Test', destination: 'home', ...extra }),
    });
    assert.equal((await handler(request())).status, 403);
    auth = true;
    assert.equal((await handler(request())).status, 503);
    configured = true;
    const repeated = await handler(request());
    assert.deepEqual(await repeated.json(), { state: 'accepted', duplicate: true });
    assert.equal(fetches, 0);

    existing = false;
    assert.equal((await handler(request({ imageUrl: 'http://cdn.example.org/logo.png' }))).status, 400);
    assert.equal(fetches, 0);

    const imageUrl = 'https://cdn.example.org/logo.png';
    assert.equal((await handler(request({
      imageUrl, testInstallation: 'f6648497-0116-4078-8106-b8592ce8d781',
    }))).status, 200);
    assert.equal(sent.token, 'device-token');
    assert.deepEqual(sent.notification, { title: 'NCA', body: 'Test', image: imageUrl });
    assert.equal(sent.android.notification.channel_id, 'nca_viewer_announcements');
    assert.equal(sent.android.notification.icon, 'nca_icon');
    assert.equal(sent.android.notification.tag, requestId);
    assert.equal(sent.android.ttl, '3600s');
    assert.equal(sent.android.collapse_key, undefined);
    assert.equal(sent.data.destination, 'home');

    const preview = await handler(request({ action: 'preview_audience' }));
    assert.equal(preview.status, 200);
    const previewBody = await preview.json();
    assert.equal(previewBody.count, 1);
    assert.match(previewBody.yangon_time, /^\d{2}:\d{2}$/);
    assert.equal(typeof previewBody.quiet_hours_yangon, 'boolean');

    assert.equal((await handler(request())).status, 200);
    assert.equal(sent.topic, 'nca_viewers');
    assert.deepEqual(sent.notification, { title: 'NCA', body: 'Test' });
    assert.equal(sent.android.ttl, '14400s');
    assert.equal(sent.android.collapse_key, 'nca_announcements_home');

    // Same announcement under a fresh campaign ID (reinstall/second
    // admin) is a content duplicate, not a second broadcast.
    const fetchesBefore = fetches;
    const duplicate = await handler(request({
      id: '1a2b3c4d-5e6f-47a8-89ab-cdef01234567',
      title: '  nca ', body: 'test',
    }));
    assert.equal(duplicate.status, 409);
    assert.equal((await duplicate.json()).content_duplicate, true);
    assert.equal(fetches, fetchesBefore, 'duplicate must not reach FCM');
  } finally {
    globalThis.Deno = originalDeno;
    globalThis.fetch = originalFetch;
    delete globalThis.__ncaNotificationTestClient;
  }
});

test('every Admin gateway function is allowlisted on Cloudflare and Vercel', () => {
  // Regression: viewer-notify/auto-match-channels were invoked through
  // FunctionGateway but missing from both gateway allowlists, so the
  // audience preview (and sends) always failed before reaching Supabase.
  const root = new URL('../', import.meta.url);
  const dart = readdirSync(new URL('admin_app/lib/', root), { recursive: true })
    .filter((name) => String(name).endsWith('.dart'))
    .map((name) => readFileSync(new URL('admin_app/lib/' + name, root), 'utf8'))
    .join('\n');
  const invoked = [...dart.matchAll(/FunctionGateway\.invoke\(\s*'([^']+)'/g)]
    .map((match) => match[1]);
  assert.ok(invoked.includes('viewer-notify'));
  const worker = readFileSync(new URL('cloudflare/public-api/src/index.js', root), 'utf8');
  const relay = readFileSync(new URL('vercel/network-backup/api/proxy.js', root), 'utf8') +
    readFileSync(new URL('vercel/network-backup/api/_relay_helpers.js', root), 'utf8');
  for (const name of new Set(invoked)) {
    assert.ok(worker.includes(name), `Cloudflare gateway missing ${name}`);
    assert.ok(relay.includes(name), `Vercel relay missing ${name}`);
  }
});
