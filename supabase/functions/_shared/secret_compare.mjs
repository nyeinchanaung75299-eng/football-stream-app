// Constant-time secret comparison (digest both sides first so length and
// content do not leak through timing) plus a small failed-attempt throttle
// for cron/webhook secret checks. Per-isolate only; edge/WAF limits remain
// the outer layer.
export async function sameSecret(provided, expected) {
  if (!provided || !expected ||
      typeof provided !== 'string' || typeof expected !== 'string' ||
      provided.length > 4096 || expected.length > 4096) return false;
  const encoder = new TextEncoder();
  const [a, b] = await Promise.all([provided, expected].map(
    (value) => crypto.subtle.digest('SHA-256', encoder.encode(value))));
  const left = new Uint8Array(a);
  const right = new Uint8Array(b);
  let diff = 0;
  for (let i = 0; i < left.length; i++) diff |= left[i] ^ right[i];
  return diff === 0;
}
export async function sameSecretDigest(provided, expectedHexDigest) {
  if (!provided || typeof provided !== 'string' || provided.length > 4096 ||
      !/^[a-f0-9]{64}$/i.test(expectedHexDigest || '')) return false;
  const bytes = await crypto.subtle.digest(
    'SHA-256', new TextEncoder().encode(provided));
  const digest = Array.from(new Uint8Array(bytes),
    (byte) => byte.toString(16).padStart(2, '0')).join('');
  let diff = 0;
  const expected = expectedHexDigest.toLowerCase();
  for (let i = 0; i < 64; i++) diff |= digest.charCodeAt(i) ^ expected.charCodeAt(i);
  return diff === 0;
}
const failures = new Map();
export function secretAttemptAllowed(scope, request, limit = 30) {
  // T3-16: platform-set headers only; x-forwarded-for is spoofable when
  // the function is reached directly and must not key the throttle.
  const ip = request?.headers?.get('cf-connecting-ip') ||
    request?.headers?.get('x-real-ip') || 'unknown'; // B3-47/T3-16 platform IP only
  const key = scope + ':' + ip.slice(0, 64);
  const now = Date.now();
  if (failures.size > 2048) {
    let scanned = 0;
    for (const [candidate, value] of failures) {
      if (value.until <= now) failures.delete(candidate);
      if (++scanned >= 256) break;
    }
    // Integration: shed new keys at the hard cap rather than evicting
    // unexpired failure entries (eviction resets an attacker's throttle).
    if (failures.size >= 4096 && !failures.has(key)) return false;
  }
  const entry = failures.get(key);
  return !entry || entry.until <= now || entry.count < limit;
}
export function noteSecretFailure(scope, request) {
  // T3-16: platform-set headers only; x-forwarded-for is spoofable when
  // the function is reached directly and must not key the throttle.
  const ip = request?.headers?.get('cf-connecting-ip') ||
    request?.headers?.get('x-real-ip') || 'unknown'; // B3-47/T3-16 platform IP only
  const key = scope + ':' + ip.slice(0, 64);
  const now = Date.now();
  if (failures.size > 2048 && !failures.has(key)) {
    // Expired entries only; unexpired failures are never evicted to make
    // room (see secretAttemptAllowed shed policy, hard cap below).
    let scanned = 0;
    for (const [candidate, value] of failures) {
      if (value.until <= now) failures.delete(candidate);
      if (++scanned >= 256) break;
    }
  }
  const entry = failures.get(key);
  let count;
  if (!entry || entry.until <= now) {
    if (failures.size >= 4096 && !entry) return 30; // bounded map
    failures.set(key, { count: 1, until: now + 60000 });
    count = 1;
  } else {
    entry.count += 1;
    count = entry.count;
  }
  // Backend-13 alerting hook: structured log at throttle thresholds so
  // log-based alerts can fire on secret guessing. Scope only -- never the
  // provided/expected secret, and no client IP.
  if (count === 10 || count === 30) {
    console.error(JSON.stringify({
      event: 'secret_failure_threshold', scope, failures_in_window: count,
    }));
  }
  return count;
}
