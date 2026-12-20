import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createTelegramHandler } from "../_shared/nca_private_admin_bot.mjs";
import { pickEnv, ADMIN_BOT_ENV_KEYS } from "../_shared/env_allowlist.mjs";

// T24: hand the admin handler only admin-scoped env keys.
const handler = createTelegramHandler({
  mode: "admin",
  env: pickEnv(Deno.env.toObject(), ADMIN_BOT_ENV_KEYS),
});

Deno.serve(handler);
