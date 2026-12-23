import { pathToFileURL } from "node:url";
import { BOT_COMMANDS, BOT_COMMANDS_MY } from "../supabase/functions/_shared/telegram_bot_commands.mjs";
import { telegramApiFetch } from "../supabase/functions/_shared/telegram_api.mjs";
import { parseAdminIds, mapBounded } from "../supabase/functions/_shared/telegram_shared.mjs";
// Register only after deploying both Supabase Edge Functions.
// Set tokens and webhook secrets via your PRIVATE shell environment.
// Never commit bot tokens, webhook secrets or the Telegram API URL with token.
// T13: same validation as the connect endpoint. Host derives from
// SUPABASE_URL when set (staging/customer projects); the production
// default is kept for the existing operator workflow.
// T-13: expected usernames follow env overrides (BotFather rename).
const settingsFor = (env) => [
  ["Viewer", "telegram-viewer", "TG_VIEWER_BOT_TOKEN", "TG_VIEWER_WEBHOOK_SECRET", env.TG_VIEWER_BOT_USERNAME || "NCAFootballViewer_bot"],
  ["Admin", "telegram-admin", "TG_ADMIN_BOT_TOKEN", "TG_ADMIN_WEBHOOK_SECRET", env.TG_ADMIN_BOT_USERNAME || "NCAPrivate_bot"],
];
export const validWebhookSecret = v =>
  typeof v === "string" && /^[A-Za-z0-9_-]{32,128}$/.test(v);
// T3-19: no silent production default. SUPABASE_URL is required, or the
// operator must explicitly pass --prod (env TELEGRAM_REGISTER_PROD=1).
export function functionsHost(env = process.env, { prod = false } = {}) {
  const backend = (env.SUPABASE_URL || "").replace(/\/+$/, "");
  if (backend) {
    if (!/^https:\/\/[a-z0-9-]+\.supabase\.co$/.test(backend)) return null;
    return backend + "/functions/v1/";
  }
  // B3-61/T3-19: no silent production fallback; production is reached
  // only by the operator's explicit --prod / TELEGRAM_REGISTER_PROD=1.
  if (prod || env.TELEGRAM_REGISTER_PROD === "1")
    return "https://woggzixprvyjnfjzsglz.supabase.co/functions/v1/";
  return null;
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

export async function registerWebhooks({ env = process.env, fetcher = fetch, log = console, prod = false } = {}) {
  const settings = settingsFor(env);
  const host = functionsHost(env, { prod });
  if (!host) {
    log.error("Set SUPABASE_URL (or pass --prod for production). Nothing registered.");
    return settings.length;
  }
  if (env.TG_VIEWER_WEBHOOK_SECRET &&
      env.TG_VIEWER_WEBHOOK_SECRET === env.TG_ADMIN_WEBHOOK_SECRET) {
    log.error("Viewer and Admin webhook secrets must be different. Nothing registered.");
    return settings.length;
  }
  // T3-19: verify BOTH bots (tokens, secrets, usernames) before
  // touching either webhook, so a bad Admin token cannot leave a
  // half-registered pair.
  const prepared = [];
  for (const [label, path, tokenKey, secretKey, username] of settings) {
    const token = env[tokenKey], secret = env[secretKey];
    if (!token || !validWebhookSecret(secret)) {
      log.error(label + ": missing token or invalid webhook secret (32-128 chars). Nothing registered.");
      return settings.length;
    }
    try {
      const me = await telegramCall(token, "getMe", {}, { fetcher });
      if (me.result?.username?.toLowerCase() !== username.toLowerCase()) {
        log.error(label + ": token belongs to a different Telegram bot. Nothing registered.");
        return settings.length;
      }
    } catch {
      log.error(label + ": Telegram API connection failed. Nothing registered.");
      return settings.length;
    }
    prepared.push({ label, path, token, secret });
  }
  const parsedAdmin = parseAdminIds(env.TG_ADMIN_USER_IDS);
  const adminIds = parsedAdmin.ids;
  // T-21: empty/invalid allowlist is a FAILURE (matches Connect), not
  // a log line with exit 0. Nothing is registered half-configured.
  if (!parsedAdmin.valid) {
    log.error("Admin: TG_ADMIN_USER_IDS empty/non-numeric. Nothing registered.");
    return settings.length;
  }
  let failures = 0;
  for (const { label, path, token, secret } of prepared) {
    try {
      // B3-61: commands/menu first; webhook last so a failure cannot
      // leave a live webhook with stale commands. T3-18: Admin commands
      // are scoped per allowlisted chat, broad scopes cleared first.
      // NEW-T6: same full stale-scope cleanup as telegram-connect
      // (broad scopes + language variants), then scoped commands.
      const deleteScopes = async (scopes) => {
        await Promise.all(scopes.flatMap(scope =>
          [undefined, "my", "en", "en-GB", "en-US"].map(language_code =>
            telegramCall(token, "deleteMyCommands",
              { scope, ...(language_code ? { language_code } : {}) },
              { fetcher }).catch(() => {}))));
      };
      if (label === "Admin") {
        await deleteScopes([
          { type: "default" }, { type: "all_private_chats" },
          { type: "all_group_chats" },
          { type: "all_chat_administrators" },
        ]);
        await mapBounded(adminIds.slice(0, 20), 4, async (id) => {
          await deleteScopes([
            { type: "chat_administrators", chat_id: Number(id) }]);
          for (const language_code of ["my", "en"])
            await telegramCall(token, "deleteMyCommands", {
              scope: { type: "chat", chat_id: Number(id) }, language_code,
            }, { fetcher }).catch(() => {});
          await telegramCall(token, "setMyCommands", {
            commands: BOT_COMMANDS.admin,
            scope: { type: "chat", chat_id: Number(id) },
          }, { fetcher });
        });
        if (adminIds.length > 20)
          log.error("Admin: more than 20 allowlisted IDs; command menu scoped to the first 20 only.");
      } else {
        await deleteScopes([
          { type: "all_private_chats" }, { type: "all_group_chats" },
          { type: "all_chat_administrators" },
        ]);
        await telegramCall(token, "deleteMyCommands",
          { scope: { type: "default" }, language_code: "en" }, { fetcher })
          .catch(() => {});
        await telegramCall(token, "setMyCommands", {
          commands: BOT_COMMANDS.viewer, scope: { type: "default" },
        }, { fetcher });
        await telegramCall(token, "setMyCommands", {
          commands: BOT_COMMANDS_MY.viewer, scope: { type: "default" },
          language_code: "my",
        }, { fetcher });
      }
      await telegramCall(token, "setChatMenuButton",
        { menu_button: { type: "commands" } }, { fetcher });
      const result = await telegramCall(token, "setWebhook", {
        url: host + path, secret_token: secret,
        allowed_updates: label === "Viewer"
          ? ["message", "callback_query", "my_chat_member", "inline_query"]
          : ["message", "callback_query", "my_chat_member"],
        max_connections: 10, drop_pending_updates: false,
      }, { fetcher });
      if (result.result !== true) throw new Error("Bot webhook setup failed");
      // T3-19: final verification of the registered webhook.
      const info = await telegramCall(token, "getWebhookInfo", {}, { fetcher });
      if (info.result?.url !== host + path) {
        log.error(label + ": webhook URL verification failed.");
        failures++;
        continue;
      }
      log.log(label + ": Telegram webhook and /commands menu registered" +
        " (pending=" + Number(info.result?.pending_update_count || 0) +
        ", last_error=" + (info.result?.last_error_message ? "present" : "none") + ").");
    } catch {
      log.error(label + ": Telegram API connection failed.");
      failures++;
    }
  }
  return failures;
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  if (await registerWebhooks({ prod: process.argv.includes("--prod") }) > 0)
    process.exitCode = 1;
}
