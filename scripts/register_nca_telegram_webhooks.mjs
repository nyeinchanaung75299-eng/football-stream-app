import { pathToFileURL } from "node:url";
import { BOT_COMMANDS } from "../supabase/functions/_shared/telegram_bot_commands.mjs";
import { telegramApiFetch } from "../supabase/functions/_shared/telegram_api.mjs";
// Register only after deploying both Supabase Edge Functions.
// Set tokens and webhook secrets via your PRIVATE shell environment.
// Never commit bot tokens, webhook secrets or the Telegram API URL with token.
// T13: same validation as the connect endpoint. Host derives from
// SUPABASE_URL when set (staging/customer projects); the production
// default is kept for the existing operator workflow.
const settings = [
  ["Viewer", "telegram-viewer", "TG_VIEWER_BOT_TOKEN", "TG_VIEWER_WEBHOOK_SECRET", "NCAFootballViewer_bot"],
  ["Admin", "telegram-admin", "TG_ADMIN_BOT_TOKEN", "TG_ADMIN_WEBHOOK_SECRET", "NCAPrivate_bot"],
];
export const validWebhookSecret = v =>
  typeof v === "string" && /^[A-Za-z0-9_-]{32,128}$/.test(v);
export function functionsHost(env = process.env) {
  const backend = (env.SUPABASE_URL || "").replace(/\/+$/, "");
  if (backend) {
    if (!/^https:\/\/[a-z0-9-]+\.supabase\.co$/.test(backend)) return null;
    return backend + "/functions/v1/";
  }
  return "https://woggzixprvyjnfjzsglz.supabase.co/functions/v1/";
}
export const TELEGRAM_TIMEOUT_MS = 15000;
export const MAX_TELEGRAM_RESPONSE_BYTES = 64 * 1024;

// B2-39: every Telegram call is time-bounded and its JSON body is read
// with a byte cap, so a hung or hostile response cannot wedge or bloat
// the operator run. Errors never include the token-bearing URL.
export async function telegramCall(token, method, body, { fetcher = fetch } = {}) {
  const response = await telegramApiFetch(fetcher, token, method, {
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
  const host = functionsHost(env);
  if (!host) {
    log.error("SUPABASE_URL is not a Supabase project URL. Nothing registered.");
    return settings.length;
  }
  if (env.TG_VIEWER_WEBHOOK_SECRET &&
      env.TG_VIEWER_WEBHOOK_SECRET === env.TG_ADMIN_WEBHOOK_SECRET) {
    log.error("Viewer and Admin webhook secrets must be different. Nothing registered.");
    return settings.length;
  }
  let failures = 0;
  for (const [label, path, tokenKey, secretKey, username] of settings) {
    const token = env[tokenKey], secret = env[secretKey];
    if (!token || !validWebhookSecret(secret)) {
      log.error(label + ": missing token or invalid webhook secret (32-128 chars). Nothing registered.");
      failures++;
      continue;
    }
    try {
      // T13: refuse swapped tokens before touching either webhook.
      const me = await telegramCall(token, "getMe", {}, { fetcher });
      if (me.result?.username?.toLowerCase() !== username.toLowerCase()) {
        log.error(label + ": token belongs to a different Telegram bot. Nothing registered.");
        failures++;
        continue;
      }
      const result = await telegramCall(token, "setWebhook", {
        url: host + path, secret_token: secret,
        allowed_updates: ["message", "callback_query", "my_chat_member"],
        max_connections: 4, drop_pending_updates: false,
      }, { fetcher });
      if (result.result !== true) throw new Error("Bot webhook setup failed");
      for (const [method, body] of [
        ["setMyCommands", { commands: BOT_COMMANDS[label.toLowerCase()],
          scope: label === "Admin" ? { type: "all_private_chats" } : { type: "default" } }],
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
