import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import test from 'node:test';

test('Only verified Admins can send and retrying an accepted campaign does not dispatch again', async () => {
  const originalDeno = globalThis.Deno, originalFetch = globalThis.fetch;
  const actor = '7dc6bb02-3e0e-4836-91d1-2cc72e4f453b';
  const requestId = 'dfaeba78-2057-433e-81b4-acfaf64b26d2';
  let handler, auth = false, configured = false, fetches = 0;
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
    : { from: (name) => {
        assert.equal(name, 'viewer_notification_campaigns');
        const filters = [];
        const query = {
          select: () => query,
          eq: (key, value) => { filters.push([key, value]); return query; },
          maybeSingle: async () => {
            assert.deepEqual(filters, [['id', requestId], ['actor_id', actor]]);
            return { data: { state: 'accepted' }, error: null };
          },
        };
        return query;
      } };
  globalThis.fetch = async () => { fetches++; throw new Error('Unexpected external dispatch'); };
  try {
    const source = readFileSync(new URL('../supabase/functions/viewer-notify/index.ts', import.meta.url), 'utf8')
      .replace(/^import .+\r?\n/gm, '');
    const fixture = 'const createClient = globalThis.__ncaNotificationTestClient;\n' + source;
    await import('data:text/javascript;base64,' + Buffer.from(stripTypeScriptTypes(fixture)).toString('base64'));
    const request = () => new Request('https://fixture.invalid/notify', {
      method: 'POST', headers: { Authorization: 'Bearer test' },
      body: JSON.stringify({ id: requestId, title: 'NCA', body: 'Test', destination: 'home' }),
    });
    assert.equal((await handler(request())).status, 403);
    auth = true;
    assert.equal((await handler(request())).status, 503);
    configured = true;
    const repeated = await handler(request());
    assert.deepEqual(await repeated.json(), { state: 'accepted', duplicate: true });
    assert.equal(fetches, 0);
  } finally {
    globalThis.Deno = originalDeno;
    globalThis.fetch = originalFetch;
    delete globalThis.__ncaNotificationTestClient;
  }
});
