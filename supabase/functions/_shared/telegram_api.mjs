// Single construction site for Telegram Bot API URLs (T36). The bot token
// lives in the URL path, so no other module may build or log these URLs;
// errors thrown here never include the token or the URL.
const ALLOWED_METHODS = new Set(["GET", "POST"]);
export function telegramApiFetch(fetcher, token, method, init = {}) {
  const httpMethod = String(init.method || "GET").toUpperCase();
  if (!ALLOWED_METHODS.has(httpMethod))
    throw new Error("Telegram API method not allowed");
  if (!/^[A-Za-z][A-Za-z0-9]{0,63}$/.test(String(method)))
    throw new Error("Telegram API method not allowed");
  return fetcher("https://api.telegram.org/bot" + token + "/" + method, {
    ...init,
    method: httpMethod,
    // T3-39: after ...init so a caller cannot override redirect handling
    // and make a token-bearing request follow a redirect.
    redirect: "error",
  });
}

// Strip anything token-shaped from text before it is logged or echoed.
export function redactTelegramSecrets(value) {
  return String(value ?? "")
    .replace(/\b\d{6,}:[A-Za-z0-9_-]{30,}\b/g, "[redacted]")
    .replace(/api\.telegram\.org\/bot[^/\s"']+/gi, "api.telegram.org/bot[redacted]");
}

// T-5: Telegram 429 carries parameters.retry_after (seconds). Cap the
// wait so a webhook/pulse never sleeps unboundedly.
export function telegramRetryAfterMs(status, body, capMs = 30000) {
  if (status !== 429 && body?.error_code !== 429) return null;
  const seconds = Number(body?.parameters?.retry_after);
  if (!Number.isFinite(seconds) || seconds < 0) return 1000;
  return Math.min(capMs, Math.max(250, seconds * 1000));
}
export const sleepMs = ms => new Promise(r => setTimeout(r, ms));
// T-6: only a definitive stale-file_id rejection may evict the cache.
// 429/5xx/network/403 keep it (the id is probably still valid).
export function isStaleFileIdError(status, body) {
  if (status !== 400 && body?.error_code !== 400) return false;
  const desc = String(body?.description || "");
  return /file_id|file identifier|wrong file|invalid file/i.test(desc);
}

// T-32: one send helper for both bots (429 retry_after honoured once,
// error carries only a sanitized code, never token/body).
export async function telegramSend(fetcher, token, method, body, readJson) {
  for (let attempt = 0; attempt < 2; attempt++) {
    const response = await telegramApiFetch(fetcher, token, method, {
      method: "POST", headers: { "Content-Type": "application/json" },
      body: JSON.stringify(body), signal: AbortSignal.timeout(10000),
    });
    const data = await readJson(response, { limit: 262144, fallback: null });
    if (response.ok && data?.ok === true) return data;
    const retryMs = telegramRetryAfterMs(response.status, data);
    if (retryMs !== null && attempt === 0) { await sleepMs(retryMs); continue; }
    const error = new Error("Telegram API unavailable");
    error.code = "telegram_http_" + String(response.status);
    if (typeof data?.description === "string" &&
        /message is not modified/i.test(data.description))
      error.code = "telegram_not_modified";
    throw error;
  }
}
