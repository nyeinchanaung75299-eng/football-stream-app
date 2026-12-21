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
