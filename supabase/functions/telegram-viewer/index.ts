import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createTelegramHandler } from "../_shared/nca_telegram_bot.mjs";
import { pickEnv, VIEWER_BOT_ENV_KEYS } from "../_shared/env_allowlist.mjs";

// T24: hand the viewer handler only viewer-scoped env keys, never the
// whole project secret set (admin bot token stays out of this env).
const handler = createTelegramHandler({
  mode: "viewer",
  env: pickEnv(Deno.env.toObject(), VIEWER_BOT_ENV_KEYS),
});

Deno.serve(handler);
