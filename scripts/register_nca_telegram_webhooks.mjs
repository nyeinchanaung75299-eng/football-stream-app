import { pathToFileURL } from "node:url";
import { BOT_COMMANDS } from "../supabase/functions/_shared/telegram_bot_commands.mjs";
// Register only after deploying both Supabase Edge Functions.
// Set tokens and webhook secrets via your PRIVATE shell environment.
// Never commit bot tokens, webhook secrets or the Telegram API URL with token.
const host = "https://woggzixprvyjnfjzsglz.supabase.co/functions/v1/";
const settings = [
  ["Viewer", "telegram-viewer", "TG_VIEWER_BOT_TOKEN", "TG_VIEWER_WEBHOOK_SECRET"],
  ["Admin", "telegram-admin", "TG_ADMIN_BOT_TOKEN", "TG_ADMIN_WEBHOOK_SECRET"],
];
export const TELEGRAM_TIMEOUT_MS = 15000;
export const MAX_TELEGRAM_RESPONSE_BYTES = 64 * 1024;

// B2-39: every Telegram call is time-bounded and its JSON body is read
// with a byte cap, so a hung or hostile response cannot wedge or bloat
// the operator run. Errors never include the token-bearing URL.
export async function telegramCall(token, method, body, { fetcher = fetch } = {}) {
  const response = await fetcher("https://api.telegram.org/bot" + token + "/" + method, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(body),
    redirect: "error",
    signal: AbortSignal.timeout(TELEGRAM_TIMEOUT_MS),
  });
  if (!response.body) throw new Error("Telegram API returned no body");
  const reader = response.body.getReader();
  const chunks = [];
  let size = 0;
  try {
    for (;;) {
      const { done, value } = await reader.read();
      if (done) break;
      size += value.length;
      if (size > MAX_TELEGRAM_RESPONSE_BYTES) {
        throw new Error("Telegram API response exceeds size limit");
      }
      chunks.push(value);
    }
  } finally {
    await reader.cancel().catch(() => {});
  }
  const bytes = new Uint8Array(size);
  let offset = 0;
  for (const chunk of chunks) { bytes.set(chunk, offset); offset += chunk.length; }
  let result;
  try {
    result = JSON.parse(new TextDecoder().decode(bytes));
  } catch {
    throw new Error("Telegram API returned invalid JSON");
  }
  if (!response.ok || result?.ok !== true) {
    throw new Error("Telegram API request failed");
  }
  return result;
}

export async function registerWebhooks({ env = process.env, fetcher = fetch, log = console } = {}) {
  let failures = 0;
  for (const [label, path, tokenKey, secretKey] of settings) {
    const token = env[tokenKey], secret = env[secretKey];
    if (!token || !secret || !/^[a-zA-Z0-9_-]{1,256}$/.test(secret)) {
      log.error(label + ": missing token or invalid webhook secret. Nothing registered.");
      failures++;
      continue;
    }
    try {
      const result = await telegramCall(token, "setWebhook", {
        url: host + path, secret_token: secret,
        allowed_updates: ["message", "callback_query"],
        max_connections: 4, drop_pending_updates: false,
      }, { fetcher });
      if (result.result !== true) throw new Error("Bot webhook setup failed");
      for (const [method, body] of [
        ["setMyCommands", { commands: BOT_COMMANDS[label.toLowerCase()], scope: { type: "default" } }],
        ["setChatMenuButton", { menu_button: { type: "commands" } }],
      ]) {
        await telegramCall(token, method, body, { fetcher });
      }
      log.log(label + ": Telegram webhook and /commands menu registered.");
    } catch {
      log.error(label + ": Telegram API connection failed.");
      failures++;
    }
  }
  return failures;
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  if (await registerWebhooks() > 0) process.exitCode = 1;
}
