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
  // W3-25: upstream 5xx is never CDN-cached, so a transient failure cannot
  // pin a broken logo; only the 404 negative cache is shared.
  : status >= 500
    ? { ...publicHeaders, 'Cache-Control': 'no-store' }
    : { ...publicHeaders,
        'Cache-Control': status === 404 ? 'public, max-age=60, stale-while-revalidate=300' : 'public, max-age=0',
        'Vercel-CDN-Cache-Control': status === 404
          ? 'public, s-maxage=300, stale-while-revalidate=600'
          : 'public, s-maxage=30, stale-while-revalidate=60' } });
// Per-isolate soft limit (B2-18): unique-ID enumeration is bounded even
// though successful images are CDN-cached for a day.
const logoLimits = new Map();
function allowLogo(request) {
  const ip = (request.headers.get('x-real-ip') || '').trim().slice(0, 64); // B3-12 platform header only
  const now = Date.now();
  // W-14: an absent platform IP gets one shared bounded bucket (2x a
  // single IP), never fail-open.
  const id = (ip || 'noip') + ':' + Math.floor(now / 60000);
  if (logoLimits.size > 4096) {
    for (const [key, value] of logoLimits) if (value.expiresAt <= now) logoLimits.delete(key);
    if (logoLimits.size >= 8192 && !logoLimits.has(id)) return false;
  }
  const current = logoLimits.get(id);
  if ((current?.count || 0) >= (ip ? 240 : 480)) return false;
  logoLimits.set(id, { count: (current?.count || 0) + 1, expiresAt: now + 120000 });
  return true;
}
const legacyHosts = new Set(['images.fotmob.com', 'thumb.wikimedia.org']);
const maxImageBytes = 512 * 1024;

function imageSource(value) {
  let url;
  try { url = new URL(value); } catch (_) { return null; }
  if (url.protocol !== 'https:' || url.port || url.username || url.password ||
      isIP(url.hostname) || !url.hostname.includes('.') ||
      /(?:^|\.)(?:localhost|local|internal|test|invalid)$/.test(url.hostname)) return null;
  // W2-16: legacy URLs must look like the logo paths those hosts
  // actually serve, not arbitrary paths on an allowlisted host.
  const path = url.pathname;
  if (path.length > 512 ||
      !(/(?:^|\/)image_resources\//.test(path) ||
        /(?:^|\/)wikipedia\//.test(path) ||
        /\.(?:png|jpe?g|webp)$/i.test(path))) return null;
  return url;
}

async function cachedWorkerImage(request, path, version = '') {
  const ifNoneMatch = request.headers.get('if-none-match');
  // W-36: timeout covers headers only; a slow client download of an
  // already-accepted image must not be killed mid-body.
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 7500);
  let response;
  const fetchImage = (method) => fetch(
    'https://football-api.nyeinchanaung.us.ci' + path, {
      signal: AbortSignal.any([request.signal, controller.signal]),
      method,
      headers: {Accept: 'image/png,image/jpeg,image/webp',
        ...(ifNoneMatch ? {'If-None-Match': ifNoneMatch} : {})},
      redirect: 'error',
    });
  try {
    response = await fetchImage(request.method === 'HEAD' ? 'HEAD' : 'GET');
    // W3-25: if the Worker refuses HEAD, prove existence with a GET whose
    // body is cancelled after headers instead of failing the HEAD (the
    // body is never relayed for HEAD below).
    if (request.method === 'HEAD' && [405, 501].includes(response.status)) {
      await response.body?.cancel();
      response = await fetchImage('GET');
      await response.body?.cancel();
      response = new Response(null, { status: response.status,
        headers: response.headers });
    }
  } finally { clearTimeout(timer); }
  // S4: propagate the worker ETag/304 so revalidation stays header-only
  // even on the Vercel fallback path.
  const etag = response.headers.get('etag');
  // W3-25: a caller-supplied ?v= is only a claim. Immutable caching is
  // granted only when v actually matches the upstream ETag (the content
  // hash); a fake/mismatched v gets the normal day-long cache instead of
  // pinning a stale logo for a year.
  const versioned = Boolean(version && etag &&
    etag.replace(/^W\//, '').replaceAll('"', '').startsWith(version));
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
  // W2-17: a declared length over the cap is refused up front, and the
  // body's magic bytes must match an image type before anything is
  // relayed under an image Content-Type.
  if (Number(response.headers.get('Content-Length') || 0) > maxImageBytes) {
    await response.body?.cancel(); throw Error('Image too large');
  }
  // Count streamed bytes against the image cap (B2-18/W-36); never relay
  // an unbounded body from a chunked/lying-length upstream.
  const reader = response.body?.getReader();
  let size = 0;
  let sniffed = request.method === 'HEAD';
  let head = [];
  let headSize = 0;
  // W-14: one re-armed idle timer, cleared on every chunk, instead of
  // a fresh 15s timer accumulating per pull.
  let idleTimer = null;
  const readChunk = () => Promise.race([reader.read(),
    new Promise((_, reject) => {
      clearTimeout(idleTimer);
      idleTimer = setTimeout(
        () => reject(new Error('Image body idle timeout')), 15000);
      idleTimer.unref?.();
    })]).finally(() => clearTimeout(idleTimer));
  const bounded = reader ? new ReadableStream({
    async pull(stream) {
      try {
        const { done, value } = await readChunk();
        if (done) {
          if (!sniffed) {
            if (!imageType(Buffer.concat(head, headSize)))
              throw new Error('Invalid image');
            for (const part of head) stream.enqueue(part);
            head = [];
          }
          stream.close(); return;
        }
        size += value.byteLength;
        if (size > maxImageBytes) throw new Error('Image too large');
        if (!sniffed) {
          head.push(Buffer.from(value)); headSize += value.byteLength;
          if (headSize < 12) return;
          if (!imageType(Buffer.concat(head, headSize)))
            throw new Error('Invalid image');
          sniffed = true;
          for (const part of head) stream.enqueue(part);
          head = [];
          return;
        }
        stream.enqueue(value);
      } catch (error) {
        clearTimeout(idleTimer);
        await reader.cancel().catch(() => {});
        stream.error(error);
      }
    },
    cancel(reason) {
      clearTimeout(idleTimer);
      return reader.cancel(reason).catch(() => {});
    },
  }) : null;
  return new Response(request.method === 'HEAD' ? null : bounded, {headers: {...publicHeaders,
    'Content-Type': type, ...(etag ? {ETag: etag} : {}),
    'Cache-Control': cacheControl,
    'Vercel-CDN-Cache-Control': cdnCacheControl}});
}

// W2-16: legacy images get a dimension cap as well as the byte cap,
// so a tiny compressed 8000x8000 image cannot blow up decoders.
function imageDimensions(data, type) {
  try {
    if (type === 'image/png' && data.length >= 24)
      return [data.readUInt32BE(16), data.readUInt32BE(20)];
    if (type === 'image/jpeg') {
      let offset = 2;
      while (offset + 9 < data.length) {
        if (data[offset] !== 0xff) return null;
        const marker = data[offset + 1];
        const length = data.readUInt16BE(offset + 2);
        if (marker >= 0xc0 && marker <= 0xcf &&
            ![0xc4, 0xc8, 0xcc].includes(marker))
          return [data.readUInt16BE(offset + 7),
            data.readUInt16BE(offset + 5)];
        offset += 2 + length;
      }
      return null;
    }
    if (type === 'image/webp' && data.length >= 30) {
      const chunk = data.toString('ascii', 12, 16);
      if (chunk === 'VP8X')
        return [1 + data.readUIntLE(24, 3), 1 + data.readUIntLE(27, 3)];
      if (chunk === 'VP8L') {
        const bits = data.readUInt32LE(21);
        return [1 + (bits & 0x3fff), 1 + ((bits >> 14) & 0x3fff)];
      }
      if (chunk === 'VP8 ')
        return [data.readUInt16LE(26) & 0x3fff,
          data.readUInt16LE(28) & 0x3fff];
    }
  } catch (_) {}
  return null;
}
function imageType(data) {
  if (data.length >= 8 && data.subarray(0, 8).equals(Buffer.from('89504e470d0a1a0a', 'hex'))) return 'image/png';
  if (data.length >= 3 && data.subarray(0, 3).equals(Buffer.from('ffd8ff', 'hex'))) return 'image/jpeg';
  if (data.length >= 12 && data.toString('ascii', 0, 4) === 'RIFF' &&
      data.toString('ascii', 8, 12) === 'WEBP') return 'image/webp';
  return null;
}

async function downloadImage(source, headOnly = false) {
  // W3-25/B3-12: HEAD is answered with an upstream HEAD and never
  // downloads the full body; only if the legacy host refuses HEAD
  // (405/501) do we issue a GET, and then the body is cancelled after
  // headers instead of downloading the whole image to throw it away.
  // W2-18: the 7.5s deadline covers response headers only; the body
  // gets its own idle bound below instead of being cut mid-download
  // by a timer armed before the first byte.
  const headerFetch = async (method) => {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), 7500);
    try {
      return await fetch(source, {
        method, redirect: 'error', signal: controller.signal,
        headers: { Accept: 'image/png,image/jpeg,image/webp' },
      });
    } finally { clearTimeout(timer); }
  };
  let upstream = await headerFetch(headOnly ? 'HEAD' : 'GET');
  if (headOnly && [405, 501].includes(upstream.status)) {
    await upstream.body?.cancel();
    upstream = await headerFetch('GET');
    const type = upstream.headers.get('Content-Type') || '';
    await upstream.body?.cancel();
    if (!upstream.ok || !/^image\/(png|jpe?g|webp)(?:;|$)/i.test(type)) {
      throw new Error('Image unavailable');
    }
    return new Response(null, { status: 200, headers: {
      ...publicHeaders, 'Content-Type': type,
      'Cache-Control': 'public, max-age=3600, stale-while-revalidate=86400',
      'Vercel-CDN-Cache-Control': 'public, s-maxage=86400, stale-while-revalidate=86400',
    } });
  }
  if (headOnly) {
    const type = upstream.headers.get('Content-Type') || '';
    await upstream.body?.cancel();
    if (!upstream.ok || !/^image\/(png|jpe?g|webp)(?:;|$)/i.test(type)) {
      throw new Error('Image unavailable');
    }
    return new Response(null, { status: 200, headers: {
      ...publicHeaders, 'Content-Type': type,
      'Cache-Control': 'public, max-age=3600, stale-while-revalidate=86400',
      'Vercel-CDN-Cache-Control': 'public, s-maxage=86400, stale-while-revalidate=86400',
    } });
  }
  if (!upstream.ok || Number(upstream.headers.get('Content-Length') || 0) > maxImageBytes) {
    await upstream.body?.cancel();
    throw new Error('Image unavailable');
  }
  const reader = upstream.body.getReader();
  const parts = [];
  let size = 0;
  let idleTimer = null;
  try {
    for (;;) {
      const part = await Promise.race([reader.read(),
        new Promise((_, reject) => {
          clearTimeout(idleTimer);
          idleTimer = setTimeout(
            () => reject(new Error('Image body idle timeout')), 15000);
          idleTimer.unref?.();
        })]).finally(() => clearTimeout(idleTimer));
      if (part.done) break;
      size += part.value.byteLength;
      if (size > maxImageBytes) throw new Error('Image too large');
      parts.push(part.value);
    }
  } finally {
    clearTimeout(idleTimer);
    await reader.cancel().catch(() => {});
  }
  const body = Buffer.concat(parts.map(part => Buffer.from(part)), size);
  const type = imageType(body);
  if (!type) throw new Error('Invalid image');
  const dimensions = imageDimensions(body, type);
  if (!dimensions || dimensions[0] > 1024 || dimensions[1] > 1024)
    throw new Error('Image dimensions too large');
  return new Response(body, { status: 200, headers: {
    ...publicHeaders,
    'Content-Type': type,
    'Cache-Control': 'public, max-age=3600, stale-while-revalidate=86400',
    'Vercel-CDN-Cache-Control': 'public, s-maxage=86400, stale-while-revalidate=86400',
  } });
}

const legacyHits = new Map();
function allowLegacy(request) {
  const ip = (request.headers.get('x-real-ip') || '').trim().slice(0, 64);
  const id = (ip || 'noip') + ':' + Math.floor(Date.now() / 60000);
  if (legacyHits.size > 4096) {
    const now = Date.now();
    for (const [key, value] of legacyHits) if (value.expiresAt <= now) legacyHits.delete(key);
    if (legacyHits.size >= 8192 && !legacyHits.has(id)) return false;
  }
  const current = legacyHits.get(id);
  if ((current?.count || 0) >= (ip ? 60 : 120)) return false;
  legacyHits.set(id, { count: (current?.count || 0) + 1, expiresAt: Date.now() + 120000 });
  return true;
}

export function OPTIONS(request) {
  // W3-3: preflight still costs an invocation; share the logo soft cap.
  if (request && !allowLogo(request)) return reply('Too many image requests', 429);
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
      const validVersion = version && /^[a-f0-9]{24,64}$/.test(version)
        ? version : '';
      // W3-25/B3-12: an unverified ?v= is not forwarded upstream (no
      // immutable cache variants there) and earns immutable caching
      // here only when it matches the upstream ETag in
      // cachedWorkerImage; a fake/mismatched v gets the normal cache.
      return await cachedWorkerImage(request, '/channel-logos/' + id, validVersion);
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
    const image = await downloadImage(source, request.method === 'HEAD');
    return request.method === 'HEAD'
      ? new Response(null, { status: image.status, headers: image.headers }) : image;
  } catch (error) {
    console.error('Channel image unavailable', { category: error?.code || error?.name || 'Error' });
    return reply('Channel image unavailable', 502);
  }
}
