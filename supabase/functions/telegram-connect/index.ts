import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createTelegramConnect } from "../_shared/telegram_connect.mjs";
import { pickEnv, TELEGRAM_CONNECT_ENV_KEYS } from "../_shared/env_allowlist.mjs";

// T24: connect registers both bots, so its allowlist is wider but exact.
Deno.serve(createTelegramConnect(
  pickEnv(Deno.env.toObject(), TELEGRAM_CONNECT_ENV_KEYS),
));
