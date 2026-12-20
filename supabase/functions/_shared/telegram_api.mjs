// Single construction site for Telegram Bot API URLs (T36). The bot token
// lives in the URL path, so no other module may build or log these URLs;
// errors thrown here never include the token or the URL.
export function telegramApiFetch(fetcher, token, method, init = {}) {
  return fetcher("https://api.telegram.org/bot" + token + "/" + method, {
    redirect: "error",
    ...init,
  });
}

// Strip anything token-shaped from text before it is logged or echoed.
export function redactTelegramSecrets(value) {
  return String(value ?? "")
    .replace(/\b\d{6,}:[A-Za-z0-9_-]{30,}\b/g, "[redacted]")
    .replace(/api\.telegram\.org\/bot[^/\s"']+/gi, "api.telegram.org/bot[redacted]");
}
