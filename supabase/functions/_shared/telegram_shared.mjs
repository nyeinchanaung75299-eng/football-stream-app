// Shared Telegram helpers (next-audit T-32/T2-22): one date formatter,
// one Myanmar-day helper, canonical admin-id parsing, grapheme-safe
// truncation. Previously duplicated per bot with drifting behaviour.
export const dateInMyanmar = (iso) => {
  const date = new Date(iso);
  return Number.isNaN(date.valueOf()) ? "Time unavailable" :
    new Intl.DateTimeFormat("en-GB", {
      timeZone: "Asia/Yangon", day: "2-digit", month: "short",
      hour: "2-digit", minute: "2-digit", hour12: true,
    }).format(date) + " MMT";
};
export const myanmarDay = (date) =>
  new Date(date.getTime() + 390 * 60000).toISOString().slice(0, 10);
// Canonical admin IDs: "00123" and "123" are the same Telegram user.
// Returns {ids:[canonical...deduped], valid:boolean} -- valid=false when
// any entry is non-numeric/zero/unsafe, so Connect can fail closed.
export function parseAdminIds(raw) {
  const parts = String(raw || "").split(",").map(s => s.trim()).filter(Boolean);
  const ids = [], seen = new Set();
  let valid = parts.length > 0;
  for (const part of parts) {
    if (!/^\d+$/.test(part)) { valid = false; continue; }
    const n = Number(part);
    if (!Number.isSafeInteger(n) || n <= 0) { valid = false; continue; }
    const canonical = String(n);
    if (!seen.has(canonical)) { seen.add(canonical); ids.push(canonical); }
  }
  return { ids, valid: valid && ids.length > 0 };
}
export function truncateGraphemes(value, limit) {
  const str = String(value ?? "");
  try {
    const segmenter = new Intl.Segmenter(undefined, { granularity: "grapheme" });
    let out = "", count = 0;
    for (const part of segmenter.segment(str)) {
      if (count >= limit) break;
      out += part.segment; count++;
    }
    return out;
  } catch (_) {
    return Array.from(str).slice(0, limit).join("");
  }
}
// Previous webhook secret is honoured only until its expiry (T2-13).
// No expiry env set = legacy behaviour (accepted until deleted), so an
// in-flight rotation is never broken by deploying this code first.
export function prevSecretActive(env, prefix, now = Date.now()) {
  if (!env?.[prefix + "_WEBHOOK_SECRET_PREV"]) return false;
  const expiry = Date.parse(env[prefix + "_WEBHOOK_SECRET_PREV_EXPIRES_AT"] || "");
  return !Number.isFinite(expiry) || expiry > now;
}
// Bounded-parallel map (T-20 connect scope loop).
export async function mapBounded(items, width, fn) {
  const results = new Array(items.length);
  let next = 0;
  await Promise.all(Array.from({ length: Math.min(width, items.length) },
    async () => {
      while (next < items.length) {
        const i = next++;
        results[i] = await fn(items[i], i);
      }
    }));
  return results;
}

// T-32/T2-22: one exact-count helper + one TTL cache for both bots.
export async function databaseCount(fetcher, env, path) {
  const response = await fetcher(
    (env.SUPABASE_URL || "").replace(/\/+$/, "") + "/rest/v1/" + path, {
      headers: { apikey: env.SUPABASE_SERVICE_ROLE_KEY,
        Authorization: "Bearer " + env.SUPABASE_SERVICE_ROLE_KEY,
        Accept: "application/json", Prefer: "count=exact" },
      signal: AbortSignal.timeout(10000),
    });
  await response.body?.cancel().catch(() => {});
  if (!response.ok) throw new Error("Database metadata unavailable");
  const total = Number(String(response.headers.get("content-range") || "")
    .split("/")[1]);
  if (!Number.isSafeInteger(total) || total < 0)
    throw new Error("Invalid database metadata");
  return total;
}
export function createTtlCache(ttlMs, maxEntries = 64) {
  const map = new Map();
  return {
    get(key) {
      const hit = map.get(key);
      if (!hit) return null;
      if (hit.inflight) return hit;
      return Date.now() - hit.at < ttlMs ? hit : null;
    },
    set(key, value) {
      map.set(key, { at: Date.now(), value });
      while (map.size > maxEntries) map.delete(map.keys().next().value);
    },
    setInflight(key, inflight) { map.set(key, { at: 0, inflight }); },
    delete(key) { map.delete(key); },
    clear() { map.clear(); },
  };
}
