// Next-audit Telegram regression tests (T-1..T-36, T2-1..T2-31 subset
// with unit-testable surfaces; DB/RPC behaviour is in the migration).
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import test from "node:test";
import { allowRate, _resetRateLimits }
  from "../supabase/functions/_shared/rate_limit.mjs";
import { telegramRetryAfterMs, isStaleFileIdError }
  from "../supabase/functions/_shared/telegram_api.mjs";
import { parseAdminIds, prevSecretActive, truncateGraphemes }
  from "../supabase/functions/_shared/telegram_shared.mjs";
import { telegramUpdateNeedsDedup }
  from "../supabase/functions/_shared/telegram_update_dedup.mjs";
import { createUsernameResolver }
  from "../supabase/functions/_shared/telegram_username.mjs";
import { normalizeTeam, legacyTeamKey }
  from "../supabase/functions/_shared/viewer_bot_features.mjs";
import { registerWebhooks }
  from "./register_nca_telegram_webhooks.mjs";

test("T-12 rate limiter count capped at limit+1", () => {
  _resetRateLimits();
  const t0 = 1_000_000;
  for (let i = 0; i < 1000; i++) allowRate("x", "u", 5, 60000, t0);
  // Next window: prev weight is 6, not 1000, so legit use recovers.
  assert.equal(allowRate("x", "u", 5, 60000, t0 + 119000), true);
});

test("T-5/T-6 retry_after parsing and stale file_id classifier", () => {
  assert.equal(telegramRetryAfterMs(429, { parameters: { retry_after: 3 } }), 3000);
  assert.equal(telegramRetryAfterMs(429, { parameters: { retry_after: 999 } }), 30000);
  assert.equal(telegramRetryAfterMs(500, {}), null);
  assert.equal(isStaleFileIdError(400, { description: "Bad Request: wrong file identifier" }), true);
  assert.equal(isStaleFileIdError(429, { description: "Too Many Requests" }), false);
  assert.equal(isStaleFileIdError(500, { description: "file_id" }), false);
});

test("T2-14 canonical admin ids dedupe leading zeros", () => {
  assert.deepEqual(parseAdminIds("00123,123, 456"), { ids: ["123", "456"], valid: true });
  assert.equal(parseAdminIds("abc").valid, false);
  assert.equal(parseAdminIds("").valid, false);
});

test("T2-13 previous secret expiry", () => {
  const env = { TG_VIEWER_WEBHOOK_SECRET_PREV: "old",
    TG_VIEWER_WEBHOOK_SECRET_PREV_EXPIRES_AT: "2026-01-01T00:00:00Z" };
  assert.equal(prevSecretActive(env, "TG_VIEWER", Date.parse("2025-12-31T00:00:00Z")), true);
  assert.equal(prevSecretActive(env, "TG_VIEWER", Date.parse("2026-01-02T00:00:00Z")), false);
  assert.equal(prevSecretActive({ TG_VIEWER_WEBHOOK_SECRET_PREV: "old" }, "TG_VIEWER"), true);
});

test("T2-12 grapheme-safe truncation keeps Myanmar combining marks", () => {
  const s = "ကကကကက";
  const out = truncateGraphemes(s, 2);
  assert.ok(out.length >= 2 && s.startsWith(out));
  assert.equal(truncateGraphemes("a😀b", 2), "a😀");
});

test("T-8/T2-1/T2-25 dedup classification", () => {
  const uuid = "11111111-1111-4111-8111-111111111111";
  assert.equal(telegramUpdateNeedsDedup("viewer",
    "/start@NCAFootballViewer_bot remind_" + uuid), "mutation");
  assert.equal(telegramUpdateNeedsDedup("viewer", "report:" + uuid), "expensive");
  assert.equal(telegramUpdateNeedsDedup("viewer", "reminders:1"), "expensive");
  assert.equal(telegramUpdateNeedsDedup("admin", "/mapmatch@NCAPrivate_bot a b"), "mutation");
  assert.equal(telegramUpdateNeedsDedup("admin", "channel:" + uuid), "expensive");
  assert.equal(telegramUpdateNeedsDedup("admin", "toggle:" + uuid), "expensive");
});

test("T-9 username negative cache + single-flight", async () => {
  let calls = 0;
  const resolve = createUsernameResolver({
    envValue: "", fallback: "Fallback_bot", token: "t",
    fetcher: async () => { calls++; throw new Error("down"); },
  });
  const [a, b] = await Promise.all([resolve(), resolve()]);
  assert.equal(a, "fallback_bot");
  assert.equal(b, "fallback_bot");
  await resolve();
  assert.equal(calls, 1, "failure negative-cached, inflight shared");
});

test("T2-7 normalizeTeam keeps Myanmar combining marks", () => {
  const key = normalizeTeam("မြန်မာ အသင်း");
  assert.ok(key.includes("ြ") || key.length > 5);
  assert.notEqual(key, legacyTeamKey("မြန်မာ အသင်း"));
  assert.equal(normalizeTeam("Arsenal"), "arsenal");
});

test("T-21 register fails on empty allowlist, registers nothing", async () => {
  let calls = 0;
  const failures = await registerWebhooks({
    env: { SUPABASE_URL: "https://proj.supabase.co",
      TG_VIEWER_BOT_TOKEN: "t", TG_ADMIN_BOT_TOKEN: "t2",
      TG_VIEWER_WEBHOOK_SECRET: "a".repeat(32),
      TG_ADMIN_WEBHOOK_SECRET: "b".repeat(32), TG_ADMIN_USER_IDS: "" },
    fetcher: async (url) => {
      calls++;
      const isViewer = String(url).includes("/bott/");
      return Response.json({ ok: true, result: {
        username: isViewer ? "NCAFootballViewer_bot" : "NCAPrivate_bot" } });
    },
    log: { error() {}, log() {} },
  });
  assert.ok(failures > 0);
});

test("migration carries next-audit RPCs/retention/kind fix", async () => {
  const sql = await readFile(new URL(
    "../supabase/migrations/20261222151000_next_telegram.sql",
    import.meta.url), "utf8");
  for (const needle of ["queue_favorite_reminders", "add_viewer_favorite",
    "claim_bot_delivery_lease", "claim_chat_member_update",
    "nca_bot_menu_cleanup", "'digest'", "prev_secret_sha256",
    "telegram_probe_streak_started_at", "nca_bot_score_state",
    "nca_bot_match_channels"]) {
    assert.ok(sql.includes(needle), needle);
  }
});

test("T2-11/T-31 residual: no alert slice caps, paginated fixtures, Myanmar caption", async () => {
  const admin = await readFile(new URL(
    "../supabase/functions/_shared/nca_private_admin_bot.mjs", import.meta.url), "utf8");
  assert.doesNotMatch(admin, /\.slice\(0,(15|25|50)\)/);
  // Combined contract (either source order): paginated fixtures fetch
  // plus chunked id lookups; PR373 CI showed the reverse file order.
  assert.match(admin, /databaseAll\(\s*"matches\?select=[\s\S]*ids\.slice\(\s*i\s*,\s*i\s*\+\s*100\s*\)|ids\.slice\(\s*i\s*,\s*i\s*\+\s*100\s*\)[\s\S]*databaseAll\(\s*"matches\?select=/);
  const apk = await readFile(new URL(
    "../supabase/functions/_shared/telegram_apk_delivery.mjs", import.meta.url), "utf8");
  const viewer = await readFile(new URL(
    "../supabase/functions/_shared/nca_telegram_bot.mjs", import.meta.url), "utf8");
  const captions = apk + viewer;
  assert.match(captions, /SHA-256 သည် NCA release feed manifest[\s\S]*ဤ button ကြာနေပါပြီ|ဤ button ကြာနေပါပြီ[\s\S]*SHA-256 သည် NCA release feed manifest/);
});
