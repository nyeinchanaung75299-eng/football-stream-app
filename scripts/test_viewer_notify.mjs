import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import test from 'node:test';

test('Viewer notifications verify Admins and only dispatch valid, new campaigns', async () => {
  const originalDeno = globalThis.Deno, originalFetch = globalThis.fetch;
  const actor = '7dc6bb02-3e0e-4836-91d1-2cc72e4f453b';
  const requestId = 'dfaeba78-2057-433e-81b4-acfaf64b26d2';
  let handler, auth = false, configured = false, fetches = 0;
  let existing = true, sent;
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
      rpc: (action) => {
        assert.equal(action, 'viewer_push_audience');
        return { abortSignal: async () => ({ data: { count: 1, test_token: 'device-token' } }) };
      },
      from: (name) => {
        assert.equal(name, 'viewer_notification_campaigns');
        const filters = [];
        const query = {
          select: () => query,
          eq: (key, value) => { filters.push([key, value]); return query; },
          maybeSingle: async () => {
            assert.deepEqual(filters, [['id', requestId]]);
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
    fetches++;
    if (url === 'https://oauth2.googleapis.com/token') {
      return Response.json({ access_token: 'fixture-oauth-token' });
    }
    assert.equal(url, 'https://fcm.googleapis.com/v1/projects/nca-admin/messages:send');
    sent = JSON.parse(options.body).message;
    return Response.json({ name: 'fixture-message' });
  };
  try {
    const source = readFileSync(new URL('../supabase/functions/viewer-notify/index.ts', import.meta.url), 'utf8')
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
      method: 'POST', headers: { Authorization: 'Bearer test' },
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
    assert.equal((await handler(request({ imageUrl: 'http://example.invalid/logo.png' }))).status, 400);
    assert.equal(fetches, 0);

    const imageUrl = 'https://example.invalid/logo.png';
    assert.equal((await handler(request({
      imageUrl, testInstallation: 'f6648497-0116-4078-8106-b8592ce8d781',
    }))).status, 200);
    assert.equal(sent.token, 'device-token');
    assert.deepEqual(sent.notification, { title: 'NCA', body: 'Test', image: imageUrl });
    assert.equal(sent.android.notification.channel_id, 'nca_viewer_announcements');
    assert.equal(sent.android.notification.icon, 'nca_icon');
    assert.equal(sent.data.destination, 'home');

    assert.equal((await handler(request())).status, 200);
    assert.equal(sent.topic, 'nca_viewers');
    assert.deepEqual(sent.notification, { title: 'NCA', body: 'Test' });
  } finally {
    globalThis.Deno = originalDeno;
    globalThis.fetch = originalFetch;
    delete globalThis.__ncaNotificationTestClient;
  }
});
