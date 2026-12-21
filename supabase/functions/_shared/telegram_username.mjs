import { telegramApiFetch } from "./telegram_api.mjs";
import { readLimitedJson } from "./limited_body.mjs";

// T3-45: bot username comes from getMe (cached 24h in-isolate), so a
// BotFather rename cannot silently break /command@Bot addressing.
// Env override wins when set (tests / staged rename); the hardcoded
// fallback is only for the first lookup failing.
export function createUsernameResolver({ envValue, fallback, token, fetcher }) {
  let cached = null; // {name, at}
  return async function botUsername() {
    if (envValue) return String(envValue).toLowerCase();
    if (cached && Date.now() - cached.at < 86400000) return cached.name;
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
    } catch (_) { /* fall through to fallback */ }
    return String(fallback || "").toLowerCase();
  };
}
