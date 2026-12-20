// Bounded per-isolate soft rate limiter (B2-01/B2-23/B2-27/B2-34/B2-35).
// No KV/DB writes: this only stops a single isolate being used to burn
// provider quota when a function URL is called directly, bypassing the
// Worker's limits. Maps are hard-capped with expiry sweep + oldest eviction
// so attacker-chosen identities cannot grow memory without bound.
const buckets = new Map();
const MAX_BUCKETS = 4096;

export function clientIp(request) {
  // Platform-set headers only. x-forwarded-for is caller-spoofable when a
  // function is reached directly, so it is deliberately not trusted here;
  // a spoofable identity would let an attacker rotate buckets at will.
  const ip = request?.headers?.get?.("cf-connecting-ip") ||
    request?.headers?.get?.("x-real-ip") || "";
  return String(ip).trim().slice(0, 64) || "unknown";
}

export function allowRate(scope, identity, limit, windowMs = 60000, now = Date.now()) {
  if (buckets.size > MAX_BUCKETS) {
    for (const [key, value] of buckets) {
      if (value.until <= now) buckets.delete(key);
    }
    while (buckets.size > MAX_BUCKETS) {
      buckets.delete(buckets.keys().next().value);
    }
  }
  const key = scope + ":" + String(identity).slice(0, 128);
  let bucket = buckets.get(key);
  if (!bucket || bucket.until <= now) {
    bucket = { count: 0, until: now + windowMs };
    buckets.set(key, bucket);
  }
  bucket.count += 1;
  return bucket.count <= limit;
}

export function allowRequestRate(request, scope, limit, windowMs = 60000) {
  return allowRate(scope, clientIp(request), limit, windowMs);
}

// Test/maintenance hook: never exposed over HTTP.
export function _resetRateLimits() { buckets.clear(); }
export function _rateLimitSize() { return buckets.size; }
