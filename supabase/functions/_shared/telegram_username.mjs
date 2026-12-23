import { telegramApiFetch } from "./telegram_api.mjs";
import { readLimitedJson } from "./limited_body.mjs";

// T3-45 + next-audit T-9: getMe username cached 24h; failures are
// negative-cached 5 minutes and concurrent lookups share one inflight
// promise, so a slow Telegram API cannot make every @Bot command pay
// an 8s getMe (unauthorized users included). Env override wins.
export function createUsernameResolver({ envValue, fallback, token, fetcher }) {
  let cached = null; // {name, at}
  let negativeUntil = 0;
  let inflight = null;
  const fallbackName = String(fallback || "").toLowerCase();
  return async function botUsername() {
    if (envValue) return String(envValue).toLowerCase();
    if (cached && Date.now() - cached.at < 86400000) return cached.name;
    if (Date.now() < negativeUntil) return fallbackName;
    if (inflight) return inflight;
    inflight = (async () => {
      try {
        const response = await telegramApiFetch(fetcher, token, "getMe", {
          method: "GET", signal: AbortSignal.timeout(8000),
        });
        const data = await readLimitedJson(response, { limit: 65536, fallback: null });
        const name = data?.result?.username;
        if (typeof name === "string" && /^[A-Za-z0-9_]{5,64}$/.test(name)) {
          cached = { name: name.toLowerCase(), at: Date.now() };
          return cached.name;
        }
      } catch (_) { /* negative-cache below */ }
      negativeUntil = Date.now() + 300000;
      return fallbackName;
    })().finally(() => { inflight = null; });
    return inflight;
  };
}
