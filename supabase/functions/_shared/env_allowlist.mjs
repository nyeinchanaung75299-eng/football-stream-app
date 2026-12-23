// T24 owner decision (2026-12-21): keep ONE Supabase project (splitting
// viewer/admin bots into separate projects would duplicate the database,
// migrations, cron and free-tier ops for a solo owner; see
// docs/AUDIT2_OWNER_DECISIONS.md for rationale and revisit triggers).
//
// Supabase Edge secrets are project-wide, so every isolate technically
// holds every secret. This allowlist is defence in depth: each handler
// only ever RECEIVES the keys it legitimately needs, so a bug, log line
// or SSRF in the viewer bot cannot reach the admin bot token through
// the env object it was handed. It is NOT a substitute for project
// separation against arbitrary code execution in the isolate; never log
// env, and rotate on any suspicion.
export function pickEnv(env, keys) {
  const picked = {};
  for (const key of keys) {
    if (env && env[key] !== undefined) picked[key] = env[key];
  }
  return picked;
}

export const VIEWER_BOT_ENV_KEYS = [
  'SUPABASE_URL',
  'SUPABASE_SERVICE_ROLE_KEY',
  'TG_VIEWER_BOT_TOKEN',
  'TG_VIEWER_BOT_USERNAME',
  'TG_VIEWER_WEBHOOK_SECRET',
  'TG_VIEWER_WEBHOOK_SECRET_PREV',
  'TG_VIEWER_WEBHOOK_SECRET_PREV_EXPIRES_AT',
  // T3-1: release-manifest verification keys must reach the handler or
  // signature/cert-pin checks can never enable in production.
  'NCA_RELEASE_MANIFEST_PUBLIC_KEY',
  'NCA_EXPECTED_SIGNING_CERT_SHA256',
  'NCA_MIN_VIEWER_BUILD',
  'NCA_MIN_ADMIN_BUILD',
];

export const ADMIN_BOT_ENV_KEYS = [
  'SUPABASE_URL',
  'SUPABASE_SERVICE_ROLE_KEY',
  'TG_ADMIN_BOT_TOKEN',
  'TG_ADMIN_BOT_USERNAME',
  'TG_ADMIN_USER_IDS',
  'TG_ADMIN_WEBHOOK_SECRET',
  'TG_ADMIN_WEBHOOK_SECRET_PREV',
  'TG_ADMIN_WEBHOOK_SECRET_PREV_EXPIRES_AT',
  // T10 private source-backup storage selection.
  'PROJECT_BACKUP_BUCKET',
  'PROJECT_BACKUP_PRIVATE_ONLY',
  'NCA_RELEASE_MANIFEST_PUBLIC_KEY',
  'NCA_EXPECTED_SIGNING_CERT_SHA256',
  'NCA_MIN_VIEWER_BUILD',
  'NCA_MIN_ADMIN_BUILD',
];

// telegram-connect registers BOTH bots' webhooks, so it legitimately
// needs both tokens; it is admin-session gated. Keep this list exact.
export const TELEGRAM_CONNECT_ENV_KEYS = [
  'SUPABASE_URL',
  'SUPABASE_ANON_KEY',
  'SUPABASE_PUBLISHABLE_KEY',
  'TELEGRAM_CONNECT_WEB_ORIGIN',
  'TELEGRAM_EXPECTED_PROJECT_REF',
  'TG_ADMIN_BOT_TOKEN',
  'TG_ADMIN_USER_IDS',
  'TG_ADMIN_WEBHOOK_SECRET',
  'TG_VIEWER_BOT_TOKEN',
  'TG_VIEWER_WEBHOOK_SECRET',
  'TG_VIEWER_BOT_USERNAME',
  'TG_ADMIN_BOT_USERNAME',
];
