import { verifyAdminSession } from "./admin_session.mjs";
import { readLimitedJson } from "./limited_body.mjs";
import { telegramApiFetch } from "./telegram_api.mjs";
import { allowRate, clientIp } from "./rate_limit.mjs";
import { parseAdminIds, mapBounded } from "./telegram_shared.mjs";
// Telegram webhook registration. Only a verified NCA Supabase Admin can trigger it.
import { BOT_COMMANDS, BOT_COMMANDS_MY } from "./telegram_bot_commands.mjs";
// Secrets are read from the Edge Function's private environment, never from the client.
const DEFAULT_WEB_ORIGIN = "https://nyeinchanaung75299-eng.github.io";
// T-13: expected username from env (rename = set TG_*_BOT_USERNAME +
// rerun Connect, no code edit); hardcoded names are only the default.
const targetsFor = (env) => [
  { label: "Viewer", name: env.TG_VIEWER_BOT_USERNAME || "NCAFootballViewer_bot", slug: "telegram-viewer", token: "TG_VIEWER_BOT_TOKEN", secret: "TG_VIEWER_WEBHOOK_SECRET" },
  { label: "Admin", name: env.TG_ADMIN_BOT_USERNAME || "NCAPrivate_bot", slug: "telegram-admin", token: "TG_ADMIN_BOT_TOKEN", secret: "TG_ADMIN_WEBHOOK_SECRET" },
];
// T12: CORS origin is configurable; the webhook project is derived from
// SUPABASE_URL below, never hardcoded, so a staging/customer deploy cannot
// repoint the production bots.
const makeHeaders = (env) => ({
  "Content-Type": "application/json",
  "Cache-Control": "no-store",
  "Access-Control-Allow-Origin": env.TELEGRAM_CONNECT_WEB_ORIGIN || DEFAULT_WEB_ORIGIN,
  "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-client-info",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
});
const validWebhookSecret = v => typeof v === "string" && /^[A-Za-z0-9_-]{32,128}$/.test(v);


export function createTelegramConnect(env, fetcher = fetch) {
  const targets = targetsFor(env);
  const headers = makeHeaders(env);
  const output = (value, status = 200) => Response.json(value, { status, headers });
  async function telegram(token, method, body) {
    // Never print request URLs: Telegram's bot token is part of this URL.
    const response = await telegramApiFetch(fetcher, token, method, {
      method: body ? "POST" : "GET",
      signal: AbortSignal.timeout(12000),
      ...(body ? { headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) } : {}),
    });
    if (!response.ok) throw new Error("Telegram API request failed");
    const result = await readLimitedJson(response, { limit: 262144, fallback: null });
    if (result?.ok !== true) throw new Error("Telegram API rejected request");
    return result.result;
  }
  return async function handle(req) {
    if (req.method === "OPTIONS") return new Response(null, { status: 204, headers });
    if (req.method !== "POST") return output({ error: "Method not allowed" }, 405);

    const backend = (env.SUPABASE_URL || "").replace(/\/+$/, "");
    const apiKey = env.SUPABASE_ANON_KEY || env.SUPABASE_PUBLISHABLE_KEY;
    if (!backend || !apiKey) return output({ error: "Supabase Auth not configured" }, 503);
    const auth = req.headers.get("Authorization") || "";
    if (!/^Bearer \S+$/.test(auth)) return output({ error: "Admin session required" }, 401);

    // T-2: pre-auth IP bucket BEFORE the session RPC, so fake-Bearer
    // floods cannot burn Supabase session checks unboundedly.
    if (!allowRate("telegram-connect-preauth", clientIp(req), 20)) {
      return output({ error: "Too many connect attempts. Try again in a minute." }, 429);
    }
    const verified = await verifyAdminSession({
      authorization: auth, base: backend, key: apiKey, fetcher,
    });
    if (!verified.ok) {
      return output({ error: verified.status === 401 ? "Invalid Admin session"
        : verified.status === 503 ? "Could not verify Admin access" : "Admin role required" },
        verified.status);
    }

    // T12: manual connect is rare; cap it so it cannot be used to churn
    // webhook registrations (also bounds Vercel-relay fallback use).
    if (!allowRate("telegram-connect", clientIp(req), 5) ||
        !allowRate("telegram-connect-actor", String(verified.actorId || "unknown"), 5)) {
      return output({ error: "Too many connect attempts. Try again in a minute." }, 429);
    }
    const projectRef = backend.match(/^https:\/\/([a-z0-9-]+)\.supabase\.co$/)?.[1];
    if (!projectRef) {
      return output({ error: "SUPABASE_URL is not a Supabase project URL." }, 503);
    }
    if (env.TELEGRAM_EXPECTED_PROJECT_REF &&
        env.TELEGRAM_EXPECTED_PROJECT_REF !== projectRef) {
      return output({ error: "SUPABASE_URL project does not match TELEGRAM_EXPECTED_PROJECT_REF." }, 409);
    }
    const missing = targets.filter(t => !env[t.token] || !validWebhookSecret(env[t.secret]));
    if (missing.length) {
      return output({
        error: "Missing bot tokens or invalid webhook secrets (use 32–128 random letters/digits/_/-).",
        bots: missing.map(t => t.label),
      }, 409);
    }
    if (env.TG_VIEWER_WEBHOOK_SECRET === env.TG_ADMIN_WEBHOOK_SECRET) {
      return output({ error: "Viewer and Admin webhook secrets must be different." }, 409);
    }

    // T3-17: verify + register both bots in parallel; sequential calls
    // could exceed the Admin gateway deadline on slow networks.
    // T2-14/T-20: canonical (leading zeros stripped) + deduped IDs.
    const parsedAdmin = parseAdminIds(env.TG_ADMIN_USER_IDS);
    const adminIds = parsedAdmin.ids;
    const adminAllowlistConfigured = parsedAdmin.valid;
    // T-22: status-only check (no setWebhook) for the setup page.
    let requestBody = null;
    try { requestBody = await readLimitedJson(req.clone(), { limit: 4096, fallback: null }); } catch (_) {}
    if (requestBody?.action === "status") {
      const bots = await Promise.all(targets.map(async (target) => {
        try {
          const [who, status] = await Promise.all([
            telegram(env[target.token], "getMe"),
            telegram(env[target.token], "getWebhookInfo"),
          ]);
          const url = backend + "/functions/v1/" + target.slug;
          return { bot: target.label, username: who?.username || null,
            connected: status?.url === url,
            webhook_url_ok: status?.url === url,
            pending_update_count: Number(status?.pending_update_count || 0),
            last_error: status?.last_error_message ? "present" : null,
            allowed_updates: Array.isArray(status?.allowed_updates)
              ? status.allowed_updates : null, stage: "status" };
        } catch (_) {
          return { bot: target.label, username: null, connected: false,
            webhook_url_ok: false, stage: "status" };
        }
      }));
      return output({ bots, connected: bots.every(b => b.connected),
        status_only: true });
    }
    const connectStartedAt = Math.floor(Date.now() / 1000);
    const verifiedBots = await Promise.allSettled(targets.map(async (target) => {
      const who = await telegram(env[target.token], "getMe");
      if (who?.username?.toLowerCase() !== target.name.toLowerCase())
        throw new Error("wrong_bot");
      return { target, username: who.username };
    }));
    const wrongBot = verifiedBots.findIndex(r =>
      r.status === "rejected" && r.reason?.message === "wrong_bot");
    if (wrongBot >= 0)
      return output({ error: targets[wrongBot].label +
        " token belongs to a different Telegram bot." }, 409);
    if (verifiedBots.some(r => r.status === "rejected"))
      return output({ error: "Could not verify BotFather tokens with Telegram." }, 502);

    const results = await Promise.all(verifiedBots.map(async ({ value }) => {
      const { target, username } = value;
      const url = backend + "/functions/v1/" + target.slug;
      let stage = "setWebhook";
      try {
        await telegram(env[target.token], "setWebhook", {
          url, secret_token: env[target.secret],
          // #97: viewer also receives inline_query for inline search.
          allowed_updates: target.label === "Viewer"
            ? ["message", "callback_query", "my_chat_member", "inline_query"]
            : ["message", "callback_query", "my_chat_member"],
          drop_pending_updates: false, max_connections: 10, // T-7
        });
        stage = "setMyCommands";
        // NEW-T6: delete every enumerable stale scope (broad scopes and
        // language variants shadow narrower ones in Telegram's
        // precedence), not just all_private_chats/default. A removed
        // admin's per-chat scope cannot be enumerated via the Bot API;
        // the handler allowlist remains the security boundary (docs).
        // T-19/T2-15: surface delete failures as warnings; clear the
        // language variants Telegram users here plausibly carry.
        const scopeWarnings = [];
        const deleteScopes = async (scopes) => {
          await Promise.all(scopes.flatMap(scope =>
            [undefined, "my", "en", "en-GB", "en-US"].map(language_code =>
              telegram(env[target.token], "deleteMyCommands", {
                scope, ...(language_code ? { language_code } : {}),
              }).catch(() => { scopeWarnings.push("deleteMyCommands"); }))));
        };
        if (target.label === "Admin") {
          await deleteScopes([
            { type: "default" }, { type: "all_private_chats" },
            { type: "all_group_chats" },
            { type: "all_chat_administrators" },
          ]);
          await mapBounded(adminIds.slice(0, 20), 4, async (id) => {
            await deleteScopes([
              { type: "chat_administrators", chat_id: Number(id) },
            ]);
            for (const language_code of ["my", "en"])
              await telegram(env[target.token], "deleteMyCommands", {
                scope: { type: "chat", chat_id: Number(id) },
                language_code,
              }).catch(() => { scopeWarnings.push("deleteMyCommands"); });
            await telegram(env[target.token], "setMyCommands", {
              commands: BOT_COMMANDS.admin,
              scope: { type: "chat", chat_id: Number(id) },
            });
          });
        } else {
          await deleteScopes([
            { type: "all_private_chats" }, { type: "all_group_chats" },
            { type: "all_chat_administrators" },
          ]);
          await telegram(env[target.token], "deleteMyCommands", {
            scope: { type: "default" }, language_code: "en",
          }).catch(() => { scopeWarnings.push("deleteMyCommands"); });
          await telegram(env[target.token], "setMyCommands", {
            commands: BOT_COMMANDS.viewer, scope: { type: "default" },
          });
          // NEW-T5/#97: Myanmar native-menu descriptions.
          await telegram(env[target.token], "setMyCommands", {
            commands: BOT_COMMANDS_MY.viewer, scope: { type: "default" },
            language_code: "my",
          });
        }
        stage = "setChatMenuButton";
        await telegram(env[target.token], "setChatMenuButton", {
          menu_button: { type: "commands" },
        });
        stage = "getWebhookInfo";
        const status = await telegram(env[target.token], "getWebhookInfo");
        const webhookOk = status?.url === url;
        // T-19: a last_error from BEFORE this connect is stale history,
        // not a current failure.
        const lastErrorAt = Number(status?.last_error_date || 0);
        const lastError = typeof status?.last_error_message === "string" &&
          status.last_error_message && lastErrorAt >= connectStartedAt
          ? "present" : null;
        const allowlistOk = target.label !== "Admin" || adminAllowlistConfigured;
        return {
          bot: target.label, username,
          // T3-18: a present last_error means not actually connected.
          connected: webhookOk && allowlistOk && !lastError,
          webhook_url_ok: webhookOk,
          pending_update_count: Number(status?.pending_update_count || 0),
          last_error: lastError, stage: "done",
          ...(scopeWarnings.length
            ? { warnings: [...new Set(scopeWarnings)] } : {}),
          ...(target.label === "Admin"
            ? { admin_allowlist_configured: adminAllowlistConfigured,
                admin_command_chats: Math.min(20, adminIds.length),
                admin_command_scope_truncated: adminIds.length > 20 } : {}),
        };
      } catch {
        return { bot: target.label, username, connected: false,
          webhook_url_ok: false, stage };
      }
    }));
    // T12/T32: audit trail without secrets (bot labels + outcomes only).
    console.log(JSON.stringify({ event: "telegram_connect",
      actor_id: verified.actorId || null,
      bots: results.map(r => ({ bot: r.bot, connected: r.connected })) }));
    return output({ bots: results, connected: results.every(r => r.connected) },
      results.every(r => r.connected) ? 200 : 502);
  };
}
