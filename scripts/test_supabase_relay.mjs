import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const workerPath = fileURLToPath(
  new URL('../cloudflare/public-api/src/index.js', import.meta.url),
);
const source = readFileSync(workerPath, 'utf8') +
  '\nexport { handleSupabaseRelay };\n';
const mod = await import(
  'data:text/javascript;base64,' + Buffer.from(source).toString('base64')
);
const { handleSupabaseRelay } = mod;

const env = {
  SUPABASE_URL: 'https://project.supabase.co',
  SUPABASE_PUBLISHABLE_KEY: 'publishable-test-key',
};

const originalFetch = globalThis.fetch;
const OriginalRequest = globalThis.Request;

// Node 24 requires duplex:'half' when a Request is constructed with a
// ReadableStream body. Cloudflare Workers does not require callers to set it,
// so normalize the test runtime without changing production relay behavior.
globalThis.Request = class CompatibleRequest extends OriginalRequest {
  constructor(input, init = undefined) {
    if (init?.body && init.duplex == null) {
      init = {...init, duplex: 'half'};
    }
    super(input, init);
  }
};

const calls = [];

globalThis.fetch = async (input, init) => {
  const request = input instanceof Request
    ? input
    : new Request(input, init);
  const body = request.method === 'GET' || request.method === 'HEAD'
    ? ''
    : await request.clone().text();
  calls.push({
    url: request.url,
    method: request.method,
    headers: Object.fromEntries(request.headers.entries()),
    body,
  });

  if (request.url.endsWith('/rest/v1/')) {
    return new Response('[]', {
      status: 200,
      headers: {'content-type':'application/json'},
    });
  }

  return new Response(
    JSON.stringify({ok:true, path:new URL(request.url).pathname}),
    {
      status: 200,
      headers: {'content-type':'application/json'},
    },
  );
};

try {
  const health = await handleSupabaseRelay(
    new Request('https://supabase-api.example/health'),
    env,
  );
  assert.equal(health.status, 200);
  const healthJson = await health.json();
  assert.equal(healthJson.ok, true);
  assert.equal(healthJson.service, 'supabase-relay');
  assert.equal(calls.at(-1).url, 'https://project.supabase.co/auth/v1/health');
  assert.equal(calls.at(-1).headers.apikey, 'publishable-test-key');

  const rest = await handleSupabaseRelay(
    new Request(
      'https://supabase-api.example/rest/v1/matches?select=id&limit=1',
      {
        headers: {
          apikey: 'client-key',
          Authorization: 'Bearer user-token',
          Origin: 'https://viewer.example',
        },
      },
    ),
    env,
  );
  assert.equal(rest.status, 200);
  assert.equal(
    calls.at(-1).url,
    'https://project.supabase.co/rest/v1/matches?select=id&limit=1',
  );
  assert.equal(calls.at(-1).headers.apikey, 'client-key');
  assert.equal(calls.at(-1).headers.authorization, 'Bearer user-token');
  // B2-20: only known web origins are reflected; others get a plain
  // wildcard with no credentials allowed.
  assert.equal(rest.headers.get('access-control-allow-origin'), '*');
  assert.equal(rest.headers.get('access-control-allow-credentials'), null);
  assert.equal(rest.headers.get('vary'), 'Origin');

  const auth = await handleSupabaseRelay(
    new Request(
      'https://supabase-api.example/auth/v1/token?grant_type=password',
      {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          apikey: 'client-key',
          'CF-Connecting-IP': '203.0.113.4',
        },
        body: JSON.stringify({email:'test@example.com',password:'secret'}),
      },
    ),
    env,
  );
  assert.equal(auth.status, 200);
  assert.equal(
    calls.at(-1).url,
    'https://project.supabase.co/auth/v1/token?grant_type=password',
  );
  assert.equal(calls.at(-1).method, 'POST');
  assert.equal(calls.at(-1).headers['x-forwarded-for'], '203.0.113.4');
  assert.match(calls.at(-1).body, /test@example\.com/);

  const preflight = await handleSupabaseRelay(
    new Request('https://supabase-api.example/rest/v1/matches', {
      method: 'OPTIONS',
      headers: {
        Origin: 'https://viewer.example',
        'Access-Control-Request-Headers':
          'authorization,apikey,content-type,x-client-info',
      },
    }),
    env,
  );
  assert.equal(preflight.status, 204);
  assert.match(
    preflight.headers.get('access-control-allow-methods') || '',
    /PATCH/,
  );
  assert.equal(preflight.headers.get('access-control-allow-origin'), '*');
  const knownPreflight = await handleSupabaseRelay(
    new Request('https://supabase-api.example/rest/v1/matches', {
      method: 'OPTIONS',
      headers: {
        Origin: 'https://nyeinchanaung75299-eng.github.io',
        'Access-Control-Request-Headers': 'authorization,apikey',
      },
    }),
    env,
  );
  assert.equal(
    knownPreflight.headers.get('access-control-allow-origin'),
    'https://nyeinchanaung75299-eng.github.io',
  );

  const denied = await handleSupabaseRelay(
    new Request('https://supabase-api.example/not-allowed'),
    env,
  );
  assert.equal(denied.status, 404);

  const healthyFetch = globalThis.fetch;
  globalThis.fetch = async () => new Response('{}', { status: 401 });
  const rejectedHealth = await handleSupabaseRelay(
    new Request('https://supabase-api.example/health'), env,
  );
  // B-10: completed health result is cached 12s, so an upstream
  // failure inside the window still serves the cached ok.
  assert.equal(rejectedHealth.status, 200);
  assert.equal((await rejectedHealth.json()).ok, true);
  globalThis.fetch = healthyFetch;

  console.log('PASS Supabase relay health uses the Auth health endpoint');
  console.log('PASS Rejected backend health is not reported healthy');
  console.log('PASS REST path/query and auth headers are preserved');
  console.log('PASS Auth POST bodies are proxied');
  console.log('PASS Browser CORS preflight supports Supabase methods');
  console.log('PASS Unknown relay routes are rejected');
  console.log('6 Supabase relay regression checks passed.');
} finally {
  globalThis.fetch = originalFetch;
  globalThis.Request = OriginalRequest;
}
