import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createMonitor } from "./core.mjs";

// B3-35: pass only the env keys the monitor actually uses.
const KEYS = ["SUPABASE_URL", "SUPABASE_SERVICE_ROLE_KEY", "SUPABASE_ANON_KEY",
  "SUPABASE_PUBLISHABLE_KEY", "MONITOR_ENCRYPTION_KEY", "MONITOR_ENCRYPTION_KEY_OLD"];
const env: Record<string, string> = {};
for (const key of KEYS) {
  const value = Deno.env.get(key);
  if (value !== undefined) env[key] = value;
}
Deno.serve(createMonitor(env));
