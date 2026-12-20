import { isIP } from 'node:net';

const publicHeaders = {
  'Access-Control-Allow-Origin': '*',
  'X-Content-Type-Options': 'nosniff',
};
// W-36/B2-18: negative-cache misses briefly so a missing logo does not
// re-invoke the function (and Worker) on every view; 429s are never
// CDN-cached and carry Retry-After.
const reply = (message, status) => new Response(message, { status, headers: status === 429
  ? { ...publicHeaders, 'Retry-After': '60', 'Cache-Control': 'no-store' }
  : { ...publicHeaders,
      'Cache-Control': status === 404 ? 'public, max-age=60, stale-while-revalidate=300' : 'public, max-age=0',
      'Vercel-CDN-Cache-Control': status === 404
        ? 'public, s-maxage=300, stale-while-revalidate=600'
        : 'public, s-maxage=30, stale-while-revalidate=60' } });
// Per-isolate soft limit (B2-18): unique-ID enumeration is bounded even
// though successful images are CDN-cached for a day.
const logoLimits = new Map();
function allowLogo(request) {
  const ip = (request.headers.get('x-real-ip') ||
    (request.headers.get('x-forwarded-for') || '').split(',')[0] || 'unknown').trim().slice(0, 64);
  const now = Date.now();
  const id = ip + ':' + Math.floor(now / 60000);
  if (logoLimits.size > 4096) {
    for (const [key, value] of logoLimits) if (value.expiresAt <= now) logoLimits.delete(key);
    while (logoLimits.size > 4096) logoLimits.delete(logoLimits.keys().next().value);
  }
  const current = logoLimits.get(id);
  if ((current?.count || 0) >= 240) return false;
  logoLimits.set(id, { count: (current?.count || 0) + 1, expiresAt: now + 120000 });
  return true;
}
const legacyHosts = new Set(['images.fotmob.com', 'thumb.wikimedia.org']);
const maxImageBytes = 512 * 1024;

export function imageSource(value) {
  let url;
  try { url = new URL(value); } catch (_) { return null; }
  if (url.protocol !== 'https:' || url.port || url.username || url.password ||
      isIP(url.hostname) || !url.hostname.includes('.') ||
      /(?:^|\.)(?:localhost|local|internal|test|invalid)$/.test(url.hostname)) return null;
  return url;
}

async function cachedWorkerImage(request, path, versioned = false) {
  const ifNoneMatch = request.headers.get('if-none-match');
  // W-36: timeout covers headers only; a slow client download of an
  // already-accepted image must not be killed mid-body.
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 7500);
  let response;
  try {
    response = await fetch('https://football-api.nyeinchanaung.us.ci' + path, {
    signal: AbortSignal.any([request.signal, controller.signal]),
    method: request.method === 'HEAD' ? 'HEAD' : 'GET',
    headers: {Accept: 'image/png,image/jpeg,image/webp',
      ...(ifNoneMatch ? {'If-None-Match': ifNoneMatch} : {})},
    redirect: 'error',
    });
  } finally { clearTimeout(timer); }
  // S4: propagate the worker ETag/304 so revalidation stays header-only
  // even on the Vercel fallback path.
  const etag = response.headers.get('etag');
  // Versioned (?v=<hash>) logos never change: cache immutably.
  const cacheControl = versioned
    ? 'public, max-age=31536000, immutable'
    : 'public, max-age=3600, stale-while-revalidate=86400';
  const cdnCacheControl = versioned
    ? 'public, s-maxage=31536000, immutable'
    : 'public, s-maxage=86400, stale-while-revalidate=86400';
  if (response.status === 304) {
    return new Response(null, {status: 304, headers: {...publicHeaders,
      ...(etag ? {ETag: etag} : {}),
      'Cache-Control': cacheControl,
      'Vercel-CDN-Cache-Control': cdnCacheControl}});
  }
  const type = response.headers.get('Content-Type') || '';
  if (!response.ok || !/^image\/(png|jpe?g|webp)(?:;|$)/i.test(type)) {
    await response.body?.cancel(); throw Error('Image unavailable');
  }
  // Count streamed bytes against the image cap (B2-18/W-36); never relay
  // an unbounded body from a chunked/lying-length upstream.
  const reader = response.body?.getReader();
  let size = 0;
  const bounded = reader ? new ReadableStream({
    async pull(stream) {
      try {
        const { done, value } = await reader.read();
        if (done) { stream.close(); return; }
        size += value.byteLength;
        if (size > maxImageBytes) throw new Error('Image too large');
        stream.enqueue(value);
      } catch (error) {
        await reader.cancel().catch(() => {});
        stream.error(error);
      }
    },
    cancel(reason) { return reader.cancel(reason).catch(() => {}); },
  }) : null;
  return new Response(request.method === 'HEAD' ? null : bounded, {headers: {...publicHeaders,
    'Content-Type': type, ...(etag ? {ETag: etag} : {}),
    'Cache-Control': cacheControl,
    'Vercel-CDN-Cache-Control': cdnCacheControl}});
}

export function imageType(data) {
  if (data.length >= 8 && data.subarray(0, 8).equals(Buffer.from('89504e470d0a1a0a', 'hex'))) return 'image/png';
  if (data.length >= 3 && data.subarray(0, 3).equals(Buffer.from('ffd8ff', 'hex'))) return 'image/jpeg';
  if (data.length >= 12 && data.toString('ascii', 0, 4) === 'RIFF' &&
      data.toString('ascii', 8, 12) === 'WEBP') return 'image/webp';
  return null;
}

async function downloadImage(source) {
  const upstream = await fetch(source, {
    redirect: 'error',
    signal: AbortSignal.timeout(7500),
    headers: { Accept: 'image/png,image/jpeg,image/webp' },
  });
  if (!upstream.ok || Number(upstream.headers.get('Content-Length') || 0) > maxImageBytes) {
    await upstream.body?.cancel();
    throw new Error('Image unavailable');
  }
  const reader = upstream.body.getReader();
  const parts = [];
  let size = 0;
  try {
    for (;;) {
      const part = await reader.read();
      if (part.done) break;
      size += part.value.byteLength;
      if (size > maxImageBytes) throw new Error('Image too large');
      parts.push(part.value);
    }
  } finally { await reader.cancel().catch(() => {}); }
  const body = Buffer.concat(parts.map(part => Buffer.from(part)), size);
  const type = imageType(body);
  if (!type) throw new Error('Invalid image');
  return new Response(body, { status: 200, headers: {
    ...publicHeaders,
    'Content-Type': type,
    'Cache-Control': 'public, max-age=3600, stale-while-revalidate=86400',
    'Vercel-CDN-Cache-Control': 'public, s-maxage=86400, stale-while-revalidate=86400',
  } });
}

const legacyHits = new Map();
function allowLegacy(request) {
  const ip = (request.headers.get('x-real-ip') ||
    (request.headers.get('x-forwarded-for') || '').split(',')[0] || '').trim().slice(0, 64);
  const id = ip + ':' + Math.floor(Date.now() / 60000);
  if (legacyHits.size > 4096) {
    const now = Date.now();
    for (const [key, value] of legacyHits) if (value.expiresAt <= now) legacyHits.delete(key);
    while (legacyHits.size >= 8192) legacyHits.delete(legacyHits.keys().next().value);
  }
  const current = legacyHits.get(id);
  if ((current?.count || 0) >= 60) return false;
  legacyHits.set(id, { count: (current?.count || 0) + 1, expiresAt: Date.now() + 120000 });
  return true;
}

export function OPTIONS() {
  return new Response(null, { status: 204, headers: { ...publicHeaders,
    'Access-Control-Allow-Methods': 'GET, HEAD, OPTIONS',
    'Access-Control-Max-Age': '86400', 'Cache-Control': 'public, max-age=86400' } });
}
export async function HEAD(request) {
  const response = await GET(request);
  return new Response(null, { status: response.status, headers: response.headers });
}
export async function GET(request) {
  if (!allowLogo(request)) return reply('Too many image requests', 429);
  const query = new URL(request.url).searchParams;
  const id = query.get('id');
  const team = query.get('team');
  try {
    let source;
    if (team !== null) {
      if (!/^\d{1,12}$/.test(team)) return reply('Team image unavailable', 404);
      return await cachedWorkerImage(request, '/team-logos/' + team);
    } else if (id && /^[0-9a-fA-F-]{36}$/.test(id)) {
      const version = query.get('v');
      const suffix = version && /^[a-f0-9]{24,64}$/.test(version)
        ? '?v=' + version : '';
      return await cachedWorkerImage(request, '/channel-logos/' + id + suffix, Boolean(suffix));
    } else if (!id && query.has('url')) {
      // Keep previously published URLs working without an open URL proxy.
      source = imageSource(query.get('url'));
      if (source && !legacyHosts.has(source.hostname)) source = null;
    }
    if (!source) return reply('Channel image unavailable', 404);
    // Legacy ?url= URLs stay working for old clients but are rate-limited;
    // new clients use id/team routes above.
    if (!allowLegacy(request)) {
      const limited = reply('Channel image unavailable', 429);
      limited.headers.set('Retry-After', '60');
      return limited;
    }
    const image = await downloadImage(source);
    return request.method === 'HEAD'
      ? new Response(null, { status: image.status, headers: image.headers }) : image;
  } catch (error) {
    console.error('Channel image unavailable', { category: error?.code || error?.name || 'Error' });
    return reply('Channel image unavailable', 502);
  }
}
