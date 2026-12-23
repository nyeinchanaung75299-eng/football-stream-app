// B3-59: one shared source-line builder for Cola/Fawa (and any future
// source browser) instead of per-source copies of type/quality/expiry
// detection and line shaping. Behaviour is byte-identical to the copies
// it replaced in soco-links/index.ts.
import {publicSourceUrl} from './darkbyte_catalog.mjs';

export function detectStreamType(url) {
  const lower = String(url || '').toLowerCase();
  if (lower.includes('.m3u8')) return 'hls';
  if (lower.includes('.mpd')) return 'dash';
  if (lower.includes('.flv')) return 'flv';
  if (lower.includes('.mp4')) return 'mp4';
  return 'auto';
}

export function qualityFromUrl(url) {
  const lower = String(url || '').toLowerCase();
  if (/(1080|fhd|_hd|lhd)/.test(lower)) return '1080p';
  if (/(720|_sd|lsd)/.test(lower)) return '720p';
  return 'Auto';
}

export function streamExpiry(value) {
  if (!value) return null;
  try {
    const url = new URL(value);
    const txTime = url.searchParams.get('txTime');
    if (txTime) {
      const seconds = Number.parseInt(txTime, 16);
      if (Number.isFinite(seconds) && seconds > 0)
        return new Date(seconds * 1000).toISOString();
    }
    const authKey = url.searchParams.get('auth_key');
    if (authKey) {
      const seconds = Number.parseInt(authKey.split('-')[0], 10);
      if (Number.isFinite(seconds) && seconds > 0)
        return new Date(seconds * 1000).toISOString();
    }
  } catch { /* unparseable URL: no expiry */ }
  return null;
}

// Validate a provider media URL: http(s), known media extension, and the
// shared public-host policy (no IP literals/ports/private hosts).
export function sourceMediaUrl(value) {
  const raw = String(value ?? '').trim();
  if (!/^https?:\/\//i.test(raw)) return null;
  if (detectStreamType(raw) === 'auto') return null;
  const url = publicSourceUrl(raw);
  return url ? url.toString() : null;
}

// Shape one source-browser line, or null when the URL is not a playable
// media type. Callers supply their own label/referer/origin.
export function buildSourceLine({url, label, referer, origin}) {
  const type = detectStreamType(url);
  if (type === 'auto') return null;
  return {
    label,
    stream_type: type,
    resolution: qualityFromUrl(url),
    url,
    referer,
    origin,
    expires_at: streamExpiry(url),
  };
}
