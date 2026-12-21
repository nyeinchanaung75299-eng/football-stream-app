import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const workerPath = fileURLToPath(
  new URL('../cloudflare/public-api/src/index.js', import.meta.url),
);
const source = readFileSync(workerPath, 'utf8') +
  '\nexport { advertisedLinkCount, protectedClientLinks, rewriteDashManifest, rewriteHlsPlaylist, resolveProtectedTarget, workerFetchUrl, isFawaSession, decryptPlaybackSession, claimPlaybackBudget };\n';
const mod = await import(
  'data:text/javascript;base64,' + Buffer.from(source).toString('base64')
);

const {
  advertisedLinkCount,
  protectedClientLinks,
  rewriteDashManifest,
  rewriteHlsPlaylist,
  resolveProtectedTarget,
  workerFetchUrl,
  isFawaSession,
  decryptPlaybackSession,
  claimPlaybackBudget,
} = mod;

const env = {
  PLAYBACK_BACKEND_SECRET: 'unit-test-playback-secret',
};

const dashRow = {
  id: 'dash-clear',
  label: 'DASH',
  resolution: '1080p',
  stream_type: 'dash',
  stream_url: 'https://media.example.com/live/manifest.mpd',
  referer: '',
  origin: '',
  key_id: '',
  key_data: '',
  use_webview: false,
  is_active: true,
  priority: 1,
  available_from: null,
  expires_at: null,
  health_status: 'healthy',
};

assert.equal(
  advertisedLinkCount([dashRow]),
  1,
  'eligible non-DRM DASH must be advertised',
);
const keyedDashRow = {
  ...dashRow,
  id: 'dash-keyed',
  key_id: 'secret-id',
  key_data: 'secret-key',
};
assert.equal(
  advertisedLinkCount([keyedDashRow]),
  1,
  'keyed DASH must remain visible in public line-count metadata',
);
const keyedProtectedRows = await protectedClientLinks(
  [keyedDashRow],
  env,
  'https://football-api.example',
);
assert.equal(keyedProtectedRows.length, 1);
assert.match(
  keyedProtectedRows[0].stream_url,
  /^https:\/\/football-api\.example\/p\//,
);
assert.equal(keyedProtectedRows[0].key_id, 'secret-id');
// Backend-3: raw ClearKey value is never emitted in list responses; it is
// served only by the encrypted session's license endpoint.
assert.equal(keyedProtectedRows[0].key_data, null);
assert.equal(keyedProtectedRows[0].has_clearkey, true);
assert.match(keyedProtectedRows[0].clearkey_license_url,
  /^https:\/\/football-api\.example\/p\/[A-Za-z0-9_-]+\/clearkey$/);
assert.ok(!JSON.stringify(keyedProtectedRows).includes('secret-key'));

const protectedRows = await protectedClientLinks(
  [dashRow],
  env,
  'https://football-api.example',
);
assert.equal(protectedRows.length, 1);
assert.equal(protectedRows[0].stream_type, 'dash');
assert.match(protectedRows[0].stream_url, /^https:\/\/football-api\.example\/p\//);
assert.equal(protectedRows[0].key_id, null);
assert.equal(protectedRows[0].key_data, null);

const sessionToken = protectedRows[0].stream_url.split('/').pop();
const session = await decryptPlaybackSession(
  sessionToken,
  env.PLAYBACK_BACKEND_SECRET,
);
assert.equal(session.t, 'dash');

// B2-11: with PLAYBACK_SESSION_SECRET set, new sessions are encrypted
// with the dedicated secret (gateway secret alone cannot decrypt),
// while the dual-decrypt candidate list still opens legacy sessions.
const dedicatedEnv = { ...env, PLAYBACK_SESSION_SECRET: 'dedicated-session-secret' };
const dedicatedRows = await protectedClientLinks(
  [dashRow], dedicatedEnv, 'https://football-api.example');
const dedicatedToken = dedicatedRows[0].stream_url.split('/').pop();
await assert.rejects(
  decryptPlaybackSession(dedicatedToken, env.PLAYBACK_BACKEND_SECRET));
assert.equal((await decryptPlaybackSession(dedicatedToken,
  ['dedicated-session-secret', env.PLAYBACK_BACKEND_SECRET])).t, 'dash');
assert.equal((await decryptPlaybackSession(sessionToken,
  ['dedicated-session-secret', env.PLAYBACK_BACKEND_SECRET])).t, 'dash');

const simpleMpd = `<?xml version="1.0"?>
<MPD type="dynamic">
  <Period>
    <AdaptationSet>
      <Representation id="v1">
        <SegmentTemplate
          initialization="init-$RepresentationID$.m4s"
          media="chunk-$RepresentationID$-$Number%05d$.m4s" />
      </Representation>
    </AdaptationSet>
  </Period>
</MPD>`;

const simpleRewritten = await rewriteDashManifest(
  simpleMpd,
  'https://media.example.com/live/manifest.mpd?token=hidden',
  sessionToken,
  session.k,
  'https://football-api.example',
);
assert.ok(!simpleRewritten.includes('media.example'));
const injectedBase = simpleRewritten.match(
  /<BaseURL>https:\/\/football-api\.example\/p\/[^/]+\/b\/([^/]+)\/<\/BaseURL>/,
);
assert.ok(injectedBase, 'manifest without BaseURL must get a protected base');
const segmentTarget = await resolveProtectedTarget(
  'b/' + injectedBase[1] + '/chunk-v1-00001.m4s',
  session,
  'https://football-api.example/p/' + sessionToken +
    '/b/' + injectedBase[1] + '/chunk-v1-00001.m4s',
);
assert.equal(segmentTarget, 'https://media.example.com/live/chunk-v1-00001.m4s');

const nestedOnlyMpd = `<MPD>
  <Period>
    <AdaptationSet>
      <BaseURL>video/</BaseURL>
      <Representation>
        <SegmentTemplate media="v-$Number$.m4s" />
      </Representation>
    </AdaptationSet>
    <AdaptationSet>
      <Representation>
        <SegmentTemplate media="a-$Number$.m4s" />
      </Representation>
    </AdaptationSet>
  </Period>
</MPD>`;

const nestedRewritten = await rewriteDashManifest(
  nestedOnlyMpd,
  'https://media.example.com/live/manifest.mpd',
  sessionToken,
  session.k,
  'https://football-api.example',
);
const rootBases = [...nestedRewritten.matchAll(
  /<MPD[^>]*><BaseURL>https:\/\/football-api\.example\/p\/[^/]+\/b\/([^/]+)\/<\/BaseURL>/g,
)];
assert.equal(
  rootBases.length,
  1,
  'nested-only BaseURL manifests must still receive one protected MPD-level base',
);
assert.ok(
  !nestedRewritten.includes('media.example') &&
    !nestedRewritten.includes('https://cdn.example'),
  'nested-only BaseURL rewrite must not expose upstream hosts',
);

const absoluteMpd = `<MPD>
  <BaseURL>https://cdn.example.com/sports/game/</BaseURL>
  <Period>
    <AdaptationSet>
      <Representation>
        <SegmentTemplate
          initialization="https://cdn.example.com/sports/game/init-$RepresentationID$.m4s"
          media="https://cdn.example.com/sports/game/seg-$Number$.m4s?edge=1&amp;x=2" />
      </Representation>
    </AdaptationSet>
  </Period>
</MPD>`;

const absoluteRewritten = await rewriteDashManifest(
  absoluteMpd,
  'https://origin.example/path/manifest.mpd',
  sessionToken,
  session.k,
  'https://football-api.example',
);
assert.ok(!absoluteRewritten.includes('cdn.example'));
assert.ok(absoluteRewritten.includes('$RepresentationID$'));
assert.ok(absoluteRewritten.includes('$Number$'));

const mediaMatch = absoluteRewritten.match(
  /media="https:\/\/football-api\.example\/p\/[^/]+\/b\/([^/]+)\/seg-\$Number\$\.m4s\?edge=1&amp;x=2"/,
);
assert.ok(mediaMatch, 'absolute DASH template must keep its substitution token');
const requestedPath =
  'b/' + mediaMatch[1] + '/seg-42.m4s';
const absoluteTarget = await resolveProtectedTarget(
  requestedPath,
  session,
  'https://football-api.example/p/' + sessionToken +
    '/' + requestedPath + '?edge=1&x=2',
);
assert.equal(
  absoluteTarget,
  'https://cdn.example.com/sports/game/seg-42.m4s?edge=1&x=2',
);

await assert.rejects(
  () => resolveProtectedTarget(
    'b/' + mediaMatch[1] + '/../../private.txt',
    session,
    'https://football-api.example/p/' + sessionToken +
      '/b/' + mediaMatch[1] + '/../../private.txt',
  ),
  /escaped its base/,
  'protected DASH base routes must not allow path escape',
);

const hierarchicalMpd = `<MPD>
  <BaseURL>https://cdn.example.com/sport/</BaseURL>
  <Period>
    <AdaptationSet>
      <BaseURL>season/</BaseURL>
      <Representation>
        <BaseURL>video/</BaseURL>
        <SegmentTemplate media="chunk-$Number$.m4s" initialization="init.mp4" />
      </Representation>
    </AdaptationSet>
  </Period>
</MPD>`;

const hierarchicalRewritten = await rewriteDashManifest(
  hierarchicalMpd,
  'https://origin.example/live/main.mpd',
  sessionToken,
  session.k,
  'https://football-api.example',
);
assert.ok(
  hierarchicalRewritten.includes('<BaseURL>season/</BaseURL>') &&
    hierarchicalRewritten.includes('<BaseURL>video/</BaseURL>'),
  'nested relative BaseURL values must stay relative to the protected parent',
);
assert.ok(
  !hierarchicalRewritten.includes('origin.example/live/season') &&
    !hierarchicalRewritten.includes('origin.example/live/video'),
  'nested relative BaseURL values must not be flattened against the manifest URL',
);

const rootRelativeMpd = `<MPD><Period><AdaptationSet><Representation>
  <SegmentTemplate
    initialization="/assets/init.mp4"
    media="/assets/chunk-$Number$.m4s" />
</Representation></AdaptationSet></Period></MPD>`;
const rootRelativeRewritten = await rewriteDashManifest(
  rootRelativeMpd,
  'https://origin.example/live/main.mpd',
  sessionToken,
  session.k,
  'https://football-api.example',
);
assert.ok(
  !rootRelativeRewritten.includes('initialization="/assets/') &&
    !rootRelativeRewritten.includes('media="/assets/'),
  'root-relative DASH references must stay inside the protected playback route',
);
assert.match(rootRelativeRewritten, /https:\/\/football-api\.example\/p\//);

const hls = await rewriteHlsPlaylist(
  '#EXTM3U\nsegment-1.ts\n',
  'https://media.example.com/live/master.m3u8',
  sessionToken,
  session.k,
  'https://football-api.example',
);
assert.ok(!hls.includes('media.example'));
assert.match(hls, /https:\/\/football-api\.example\/p\//);

const fawaAlias = workerFetchUrl(
  'http://193.47.62.41/hls/SZSZSZQQ.m3u8?token=abc',
);
assert.equal(
  fawaAlias.toString(),
  'http://fawa41-origin.nyeinchanaung.us.ci/hls/SZSZSZQQ.m3u8?token=abc',
  'Fawa IP literal must be routed through the DNS-only origin alias',
);
assert.equal(
  workerFetchUrl('https://media.example.com/live/master.m3u8').toString(),
  'https://media.example.com/live/master.m3u8',
  'normal upstream hostnames must stay unchanged',
);
assert.equal(
  isFawaSession({
    r: 'http://www.fawanews.sc/France%20vs%20Belgium.html',
    o: 'http://www.fawanews.sc',
  }),
  true,
  'Fawa referer/origin must select the browser-compatible request profile',
);

console.log('PASS protected non-DRM DASH is advertised');
console.log('PASS configured ClearKey DASH is returned as a protected playable line');
console.log('PASS relative DASH SegmentTemplate uses protected base routing');
console.log('PASS nested-only BaseURL manifests receive a protected root base');
console.log('PASS absolute DASH templates preserve substitution tokens');
console.log('PASS protected DASH base cannot escape its upstream path');
console.log('PASS nested DASH BaseURL hierarchy stays protected');
console.log('PASS root-relative DASH references stay protected');
console.log('PASS existing HLS rewrite remains protected');
console.log('PASS Fawa raw IP origins are routed through DNS aliases');
console.log('PASS normal upstream hostnames are not rewritten');
console.log('PASS Fawa sessions use a browser-compatible upstream profile');
const realFetch = globalThis.fetch;
try {
  const seen = [];
  globalThis.fetch = async (url, options) => {
    seen.push(String(url));
    assert.equal(options.redirect, 'manual');
    if (seen.length === 1) return Response.redirect('https://cdn.example.com/sports/live.mpd', 302);
    return new Response(simpleMpd, { headers: { 'Content-Type': 'application/dash+xml' } });
  };
  const playback = await mod.default.fetch(new Request(protectedRows[0].stream_url), env);
  assert.equal(playback.status, 200);
  assert.deepEqual(seen, [dashRow.stream_url, 'https://cdn.example.com/sports/live.mpd']);
  assert.doesNotMatch(await playback.text(), /cdn\.example\.com/);
} finally {
  globalThis.fetch = realFetch;
}
console.log('PASS validated CDN redirect retains protected manifest rewriting');
console.log('14 protected playback regression checks passed.');

// B2-19: rejected distinct IPs must not pollute the playback budget.
{
  const token = 'budget-test-token-0123456789';
  const req = (ip) => new Request('https://football-api.example/p/x',
    { headers: { 'CF-Connecting-IP': ip } });
  const claims = [];
  for (const ip of ['1.1.1.1', '2.2.2.2', '3.3.3.3', '4.4.4.4']) {
    const claim = claimPlaybackBudget(req(ip), token);
    assert.equal(claim.ok, true);
    claims.push(claim);
  }
  for (const ip of ['5.5.5.5', '6.6.6.6', '7.7.7.7']) {
    assert.equal(claimPlaybackBudget(req(ip), token).ok, false);
  }
  // The legitimate viewer's already-recorded IP still works after the
  // rejected attempts (they were not recorded).
  const again = claimPlaybackBudget(req('1.1.1.1'), token);
  assert.equal(again.ok, true);
  assert.equal(again.entry.ips.size, 4);
  for (const claim of [...claims, again]) claim.release();
  console.log('PASS B2-19 rejected IPs do not pollute playback budget');
}
