// Bounded per-isolate soft rate limiter (B2-01/B2-23/B2-27/B2-34/B2-35).
// No KV/DB writes: this only stops a single isolate being used to burn
// provider quota when a function URL is called directly, bypassing the
// Worker's limits. Maps are hard-capped with expiry sweep + oldest
// eviction so attacker-chosen identities cannot grow memory without
// bound. T3-16: global/expensive buckets are eviction-protected (a flood
// of fresh identities must not reset the global limit), and counting is
// a weighted two-window estimate so a fixed-window boundary cannot
// admit a full 2x burst. Integration: unexpired buckets are never
// evicted to make room (that resets limits); new identities are shed
// at the 8192 hard cap instead, except a protected scope may evict the
// oldest unprotected bucket so the global limit itself still starts.
const buckets = new Map();
const MAX_BUCKETS = 4096;
const PROTECTED = /(?:^|[-:])(?:global|expensive|dedup)(?:$|[-:])/;

export function clientIp(request) {
  // Platform-set headers only. x-forwarded-for is caller-spoofable when a
  // function is reached directly, so it is deliberately not trusted here;
  // a spoofable identity would let an attacker rotate buckets at will.
  const ip = request?.headers?.get?.("cf-connecting-ip") ||
    request?.headers?.get?.("x-real-ip") || "";
  return String(ip).trim().slice(0, 64) || "unknown";
}

export function allowRate(scope, identity, limit, windowMs = 60000, now = Date.now()) {
  const key = scope + ":" + String(identity).slice(0, 128);
  if (buckets.size > MAX_BUCKETS) {
    // Bounded sweep of fully stale buckets only (prev-window weighting
    // for a just-expired bucket must survive until now-windowMs).
    let scanned = 0;
    for (const [candidate, value] of buckets) {
      if (value.until <= now - windowMs) buckets.delete(candidate);
      if (++scanned >= 256) break;
    }
    if (buckets.size >= 8192 && !buckets.has(key)) {
      if (!PROTECTED.test(key)) return false; // shed, never evict unexpired
      for (const candidate of buckets.keys()) {
        if (!PROTECTED.test(candidate)) { buckets.delete(candidate); break; }
      }
      if (buckets.size >= 8192) return false;
    }
  }
  let bucket = buckets.get(key);
  if (!bucket) {
    bucket = { count: 0, prev: 0, until: now + windowMs };
    buckets.set(key, bucket);
  } else if (bucket.until <= now) {
    const elapsedWindows = Math.floor((now - bucket.until) / windowMs) + 1;
    bucket.prev = elapsedWindows === 1 ? bucket.count : 0;
    bucket.count = 0;
    bucket.until += elapsedWindows * windowMs;
  }
  // B2-14/T-12: cap stored count at limit+1 so rejected floods
  // cannot inflate the next window and lock out legit users.
  bucket.count = Math.min(bucket.count + 1, limit + 1);
  const remainingFraction = Math.max(0, (bucket.until - now) / windowMs);
  const effective = bucket.count + bucket.prev * remainingFraction;
  return effective <= limit;
}

export function allowRequestRate(request, scope, limit, windowMs = 60000) {
  return allowRate(scope, clientIp(request), limit, windowMs);
}

// Test/maintenance hook: never exposed over HTTP.
export function _resetRateLimits() { buckets.clear(); }
export function _rateLimitSize() { return buckets.size; }
