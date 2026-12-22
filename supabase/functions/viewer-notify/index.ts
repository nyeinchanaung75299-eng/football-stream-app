import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient, type SupabaseClient } from "jsr:@supabase/supabase-js@2.49.1";
import { importPKCS8, SignJWT } from "npm:jose@6.1.3";
import { readLimitedJson } from "../_shared/limited_body.mjs";
import { verifyAdminSession } from "../_shared/admin_session.mjs";
import { allowRate } from "../_shared/rate_limit.mjs";

const project = "nca-admin";
const uuid = /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-client-info",
};
const json = (data: unknown, status = 200) =>
  Response.json(data, { status, headers: { ...cors, "Cache-Control": "no-store" } });

// Asia/Yangon is UTC+6:30 year-round (no DST). Quiet hours are reported
// to Admin on preview/send, not enforced here: broadcasts use the FCM
// topic (no per-device preference reaches the server) and legitimate
// match announcements often fall in the 23:00-07:00 window, so a hard
// server block would break night-match alerts. Per-user quiet hours
// stay client-side; the FCM TTL below stops a stale night announcement
// from being delivered the next morning.
function yangonQuietHours(now = new Date()) {
  const yangon = new Date(now.getTime() + (6 * 60 + 30) * 60000);
  const hour = yangon.getUTCHours();
  return {
    yangon_time: String(hour).padStart(2, "0") + ":" +
      String(yangon.getUTCMinutes()).padStart(2, "0"),
    quiet_hours_yangon: hour >= 23 || hour < 7,
  };
}

interface Account {
  project_id: string;
  client_email: string;
  private_key: string;
}

const googleTokens = new Map<string, { token: string; reuseUntil: number }>();

function accountFromEnvironment(): Account | null {
  try {
    const raw = Deno.env.get("NCA_FCM_SERVICE_ACCOUNT_JSON");
    if (!raw) return null;
    const value = JSON.parse(raw);
    return value.project_id === project && typeof value.client_email === "string" &&
        typeof value.private_key === "string"
      ? value : null;
  } catch {
    return null;
  }
}

async function accessToken(account: Account, scope: string): Promise<string> {
  const cacheKey = `${account.client_email}:${scope}`;
  const cached = googleTokens.get(cacheKey);
  if (cached && Date.now() < cached.reuseUntil) return cached.token;
  const url = "https://oauth2.googleapis.com/token";
  const key = await importPKCS8(account.private_key, "RS256");
  const assertion = await new SignJWT({ scope }).setProtectedHeader({ alg: "RS256" })
    .setIssuer(account.client_email).setAudience(url).setIssuedAt().setExpirationTime("5m").sign(key);
  const response = await fetch(url, {
    method: "POST",
    body: new URLSearchParams({
      grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer",
      assertion,
    }),
    signal: AbortSignal.timeout(8000),
  });
  if (!response.ok) { await response.body?.cancel().catch(() => {}); throw new Error("Google authentication failed"); }
  const result = await readLimitedJson(response, { limit: 65536, fallback: null });
  if (!result) throw new Error("Google authentication failed");
  if (typeof result.access_token !== "string") throw new Error("Google authentication failed");
  if (typeof result.expires_in === "number" && result.expires_in > 60) {
    if (googleTokens.size > 16) {
      for (const [key, value] of googleTokens) if (value.reuseUntil <= Date.now()) googleTokens.delete(key);
      while (googleTokens.size > 16) googleTokens.delete(googleTokens.keys().next().value);
    }
    googleTokens.set(cacheKey, {
      token: result.access_token,
      reuseUntil: Date.now() + (Math.min(result.expires_in, 3600) - 60) * 1000,
    });
  }
  return result.access_token;
}

async function readBody(req: Request): Promise<Record<string, unknown>> {
  const reader = req.body?.getReader();
  if (!reader) throw new Error("Missing input");
  const decoder = new TextDecoder("utf-8", { fatal: true });
  let text = "", bytes = 0;
  const deadline = AbortSignal.timeout(8000);
  const cancelOnTimeout = () => { void reader.cancel().catch(() => {}); };
  deadline.addEventListener("abort", cancelOnTimeout, { once: true });
  try {
  while (true) {
    deadline.throwIfAborted();
    const { value, done } = await reader.read();
    deadline.throwIfAborted();
    if (done) break;
    bytes += value.byteLength;
    if (bytes > 8192) {
      await reader.cancel();
      throw new Error("Input too large");
    }
    text += decoder.decode(value, { stream: true });
  }
  } finally { deadline.removeEventListener("abort", cancelOnTimeout); }
  const body = JSON.parse(text + decoder.decode());
  if (typeof body !== "object" || body === null || Array.isArray(body)) throw new Error("Invalid input");
  return body;
}

async function refreshDelivery(admin: SupabaseClient, account: Account) {
  const table = Deno.env.get("NCA_FCM_BIGQUERY_TABLE") ?? "";
  if (!/^nca-admin\.[a-zA-Z0-9_]+\.[a-zA-Z0-9_]+$/.test(table)) {
    return json({ error: "Firebase delivery export is not configured. Open counts remain available." }, 503);
  }
  // B2-28: DB lease is both the cross-isolate mutex and the 15-minute
  // cooldown. It is kept after success and released on known failure.
  const leaseOwner = crypto.randomUUID();
  const claim = await admin.rpc("claim_maintenance_lease", {
    p_name: "viewer-notify-delivery-refresh", p_owner: leaseOwner, p_ttl_seconds: 900,
  }).abortSignal(AbortSignal.timeout(8000));
  if (claim.error) return json({ error: "Could not refresh Firebase delivery data." }, 503);
  if (claim.data !== true) {
    return json({ error: "Delivery data was refreshed recently. Try again later." }, 429);
  }
  const releaseLease = async () => {
    await admin.rpc("release_maintenance_lease", {
      p_name: "viewer-notify-delivery-refresh", p_owner: leaseOwner,
    }).then(() => {}, () => {});
  };
  try {
  const token = await accessToken(account, "https://www.googleapis.com/auth/bigquery");
  const response = await fetch("https://bigquery.googleapis.com/bigquery/v2/projects/nca-admin/queries", {
    method: "POST",
    headers: { Authorization: "Bearer " + token, "Content-Type": "application/json" },
    body: JSON.stringify({
      query: "SELECT analytics_label, COUNT(DISTINCT instance_id) AS devices FROM " +
        "\x60" + table + "\x60 WHERE event = 'MESSAGE_DELIVERED'" +
        " AND event_timestamp >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 14 DAY)" +
        " AND STARTS_WITH(analytics_label, 'nca_') GROUP BY analytics_label LIMIT 500",
      useLegacySql: false,
      timeoutMs: 8000,
      maximumBytesBilled: "524288000",
    }),
    signal: AbortSignal.timeout(10000),
  });
  if (!response.ok) { await response.body?.cancel().catch(() => {}); await releaseLease();
    return json({ error: "Could not read Firebase delivery data." }, 502); }
  const rows = await readLimitedJson(response, { limit: 1024 * 1024, fallback: null });
  if (!rows?.jobComplete) { await releaseLease();
    return json({ error: "Delivery data is still loading. Refresh later." }, 503); }
  const counts: { id: string; delivered: number }[] = [];
  for (const row of rows.rows ?? []) {
    const id = String(row?.f?.[0]?.v ?? "").slice(4);
    const delivered = Number(row?.f?.[1]?.v);
    if (!uuid.test(id) || !Number.isSafeInteger(delivered) || delivered < 1) continue;
    counts.push({ id, delivered });
  }
  // One bulk, monotonic update (delivered never moves backwards). Falls
  // back to guarded per-row updates before the migration is applied.
  const bulk = await admin.rpc("apply_viewer_delivery_counts", { p_counts: counts });
  if (!bulk.error) return json({ refreshed: Number(bulk.data) || 0 });
  let refreshed = 0;
  for (const { id, delivered } of counts) {
    const outcome = await admin.from("viewer_notification_campaigns")
      .update({ delivered }).eq("id", id).eq("state", "accepted")
      .or(`delivered.is.null,delivered.lt.${delivered}`);
    if (outcome.error) { await releaseLease();
      return json({ error: "Delivery report could not be saved." }, 502); }
    refreshed++;
  }
  return json({ refreshed });
  } catch (error) {
    await releaseLease(); // B3-34 known failure must not block 15 min
    throw error;
  }
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: cors });
  if (req.method !== "POST") return json({ error: "Use POST" }, 405);
  const authorization = req.headers.get("Authorization") ?? "";
  if (!/^Bearer [\w.-]+$/.test(authorization) || authorization.length > 12000) {
    return json({ error: "Sign in as Admin" }, 401);
  }
  const base = Deno.env.get("SUPABASE_URL")!;
  const verified = await verifyAdminSession({
    authorization, base, key: Deno.env.get("SUPABASE_ANON_KEY")!,
  });
  const actor = verified.actorId;
  if (!verified.ok || typeof actor !== "string" || !uuid.test(actor)) {
    return json({ error: "Admin access required" }, verified.ok ? 403 : verified.status);
  }
  let input;
  try {
    input = await readBody(req);
  } catch {
    return json({ error: "Invalid notification request" }, 400);
  }
  const admin = createClient(base, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
  if (input.action !== undefined && input.action !== "send" &&
      input.action !== "preview_audience" && input.action !== "refresh_delivery") {
    return json({ error: "Unknown notification action" }, 400); // B2-5
  }
  if (input.action === "preview_audience") {
    if (!allowRate("viewer-notify-preview", actor, 20))
      return json({ error: "Too many previews. Wait a minute." }, 429);
    const { data, error } = await admin.rpc("viewer_push_audience")
      .abortSignal(AbortSignal.timeout(8000));
    const count = Number(data?.count);
    if (error || !Number.isSafeInteger(count) || count < 0) {
      return json({ error: "Could not read notification audience." }, 502);
    }
    return json({ count, ...yangonQuietHours(),
      audience_basis: "opted_in_token_installations",
      delivery: "topic_nca_viewers",
      note: "Count is opted-in token installations; broadcast delivery uses the nca_viewers topic, so recipients may differ." });
  }
  const account = accountFromEnvironment();
  if (!account) return json({ error: "Firebase push sender is not configured." }, 503);
  if (input.action === "refresh_delivery") {
    if (!allowRate("viewer-notify-refresh", actor, 6))
      return json({ error: "Too many refreshes. Wait a minute." }, 429);
    try {
      return await refreshDelivery(admin, account);
    } catch {
      return json({ error: "Could not refresh Firebase delivery data." }, 502);
    }
  }
  const { id, destination, testInstallation } = input;
  const title = typeof input.title === "string" ? input.title.trim() : "";
  const body = typeof input.body === "string" ? input.body.trim() : "";
  if (typeof id !== "string" || !uuid.test(id) || !title || title.length > 80 ||
      !body || body.length > 240 || (destination !== "home" && destination !== "live2") ||
      (testInstallation != null && (typeof testInstallation !== "string" || !uuid.test(testInstallation)))) {
    return json({ error: "Check the title, message, destination and test device code." }, 400);
  }
  const image = typeof input.imageUrl === "string" ? input.imageUrl.trim() : "";
  if (input.imageUrl != null && typeof input.imageUrl !== "string") {
    return json({ error: "Enter a direct HTTPS image URL." }, 400);
  }
  if (image) {
    try {
      const url = new URL(image);
      if (image.length > 1024 || /\s/.test(image) || url.protocol !== "https:" ||
          !url.hostname || url.username || url.password || url.port ||
          /^\d+(\.\d+){3}$/.test(url.hostname) ||
          /(?:^|\.)(?:localhost|local|internal|test|invalid|example)$/.test(url.hostname)) {
        throw new Error("Invalid notification image");
      }
    } catch {
      return json({ error: "Enter a direct HTTPS image URL." }, 400);
    }
  }
  const payloadHash = Array.from(new Uint8Array(await crypto.subtle.digest(
    "SHA-256", new TextEncoder().encode(
      [title, body, destination, image, testInstallation ?? ""].join("\n")))),
    (byte) => byte.toString(16).padStart(2, "0")).join("");
  let previous: any = null;
  let lookup = await admin.from("viewer_notification_campaigns")
    .select("state,actor_id,payload_hash,created_at").eq("id", id).maybeSingle();
  if (lookup.error) {
    // Pre-migration schema fallback.
    lookup = await admin.from("viewer_notification_campaigns")
      .select("state,actor_id,created_at").eq("id", id).maybeSingle();
  }
  if (lookup.error) return json({ error: "Could not verify the previous request." }, 502);
  previous = lookup.data;
  if (previous) {
    if (previous.actor_id !== actor) {
      return json({ error: "This notification ID was already used." }, 409);
    }
    if (previous.payload_hash && previous.payload_hash !== payloadHash) {
      return json({ error: "This notification ID was used for a different message." }, 409);
    }
    // A campaign stuck in 'sending' past its lease is terminal 'unknown':
    // it may or may not have been delivered, so it is never auto-retried
    // under the same ID (create a new campaign to send again).
    if (previous.state === "sending" &&
        Date.now() - Date.parse(previous.created_at) > 10 * 60 * 1000) {
      await admin.from("viewer_notification_campaigns")
        .update({ state: "unknown" }).eq("id", id).eq("state", "sending");
      return json({ state: "unknown", duplicate: true });
    }
    return json({ state: previous.state, duplicate: true });
  }

  const isTestRequest = typeof testInstallation === "string";
  if (isTestRequest) {
    // B3-34: per-admin+installation test-send cooldown.
    if (!allowRate("viewer-notify-test", actor + ":" + testInstallation, 6)) {
      return json({ error: "Too many test sends. Wait a minute." }, 429);
    }
  }
  let broadcastCooldownOwner: string | null = null;
  const releaseBroadcastCooldown = async () => {
    if (!broadcastCooldownOwner) return;
    await admin.rpc("release_maintenance_lease", {
      p_name: "viewer-notify-broadcast-" + actor, p_owner: broadcastCooldownOwner,
    }).then(() => {}, () => {});
    broadcastCooldownOwner = null;
  };
  // Content dedupe: campaign-id idempotency cannot stop the same
  // announcement re-created under a fresh ID (Admin reinstall, second
  // admin, cleared form state). A DB lease keyed by the normalized
  // content hash makes the check atomic across isolates for 10 minutes;
  // it is released on known failure so a genuine retry still works, and
  // kept on accepted/unknown so viewers never get the same broadcast
  // twice. Test sends are exempt (rate-limited above instead).
  let dedupeOwner: string | null = null;
  let dedupeName = "";
  const releaseDedupe = async () => {
    if (!dedupeOwner) return;
    await admin.rpc("release_maintenance_lease", {
      p_name: dedupeName, p_owner: dedupeOwner,
    }).then(() => {}, () => {});
    dedupeOwner = null;
  };
  const releaseSendGuards = async () => {
    await releaseDedupe();
    await releaseBroadcastCooldown();
  };
  if (!isTestRequest) {
    const normalize = (value: string) =>
      value.trim().replace(/\s+/g, " ").toLowerCase();
    const dedupeHash = Array.from(new Uint8Array(await crypto.subtle.digest(
      "SHA-256", new TextEncoder().encode(
        [normalize(title), normalize(body), destination, image].join("\n")))),
      (byte) => byte.toString(16).padStart(2, "0")).join("");
    dedupeName = "viewer-notify-dedupe-" + dedupeHash.slice(0, 32);
    dedupeOwner = crypto.randomUUID();
    const dedupe = await admin.rpc("claim_maintenance_lease", {
      p_name: dedupeName, p_owner: dedupeOwner, p_ttl_seconds: 600,
    }).abortSignal(AbortSignal.timeout(8000));
    if (dedupe.error) {
      dedupeOwner = null;
      return json({ error: "Could not verify notification dedupe." }, 503);
    }
    if (dedupe.data !== true) {
      dedupeOwner = null;
      return json({ error: "The same announcement was already sent in the last 10 minutes. Change the text or wait before sending it again.",
        duplicate: true, content_duplicate: true }, 409);
    }
    // B2-28: one broadcast per admin per minute (DB lease, cross-isolate).
    broadcastCooldownOwner = crypto.randomUUID();
    const cooldown = await admin.rpc("claim_maintenance_lease", {
      p_name: "viewer-notify-broadcast-" + actor,
      p_owner: broadcastCooldownOwner, p_ttl_seconds: 60,
    }).abortSignal(AbortSignal.timeout(8000));
    if (cooldown.error) { await releaseDedupe();
      return json({ error: "Could not verify broadcast cooldown." }, 503); }
    if (cooldown.data !== true) {
      await releaseDedupe();
      return json({ error: "A broadcast was just sent. Wait a minute before sending another." }, 429);
    }
  }
  const audience = await admin.rpc("viewer_push_audience", {
    p_test_installation: testInstallation ?? null,
  }).abortSignal(AbortSignal.timeout(8000));
  if (audience.error) { await releaseSendGuards(); return json({ error: "Could not read notification audience." }, 502); }
  const targeted = Number(audience.data?.count);
  const isTest = typeof testInstallation === "string";
  if (!Number.isSafeInteger(targeted) || targeted < 1 ||
      (isTest && typeof audience.data?.test_token !== "string")) {
    await releaseSendGuards();
    return json({ error: isTest ? "Enable announcements on the test device first." : "No devices opted in yet." }, 400);
  }
  let token: string;
  try {
    token = await accessToken(account, "https://www.googleapis.com/auth/firebase.messaging");
  } catch {
    await releaseSendGuards();
    return json({ error: "Firebase credentials could not be verified." }, 502);
  }
  let saved = await admin.from("viewer_notification_campaigns").insert({
    id, actor_id: actor, title, body, destination,
    test_installation_id: testInstallation ?? null, targeted,
    payload_hash: payloadHash,
    lease_expires_at: new Date(Date.now() + 10 * 60 * 1000).toISOString(),
  });
  if (saved.error && saved.error.code !== "23505") {
    // Pre-migration schema fallback.
    saved = await admin.from("viewer_notification_campaigns").insert({
      id, actor_id: actor, title, body, destination,
      test_installation_id: testInstallation ?? null, targeted,
    });
  }
  if (saved.error?.code === "23505") {
    await releaseSendGuards(); // B-28
    return json({ state: "sending", duplicate: true });
  }
  if (saved.error) { await releaseSendGuards(); return json({ error: "Could not record the notification." }, 502); }
  const recipient = isTest ? { token: audience.data.test_token } : { topic: "nca_viewers" };
  try {
    const result = await fetch("https://fcm.googleapis.com/v1/projects/nca-admin/messages:send", {
      method: "POST",
      headers: { Authorization: "Bearer " + token, "Content-Type": "application/json" },
      body: JSON.stringify({ message: {
        ...recipient,
        notification: { title, body, ...(image ? { image } : {}) },
        android: {
          priority: "high",
          // Stale announcements must not deliver hours later when a
          // phone comes back online; offline broadcasts collapse to
          // the latest one per destination instead of stacking.
          ttl: isTest ? "3600s" : "14400s",
          ...(isTest ? {} : { collapse_key: "nca_announcements_" + destination }),
          notification: {
            channel_id: "nca_viewer_announcements",
            icon: "nca_icon",
            tag: id,
          },
        },
        data: { campaign_id: id, destination },
        fcm_options: { analytics_label: "nca_" + id },
      } }),
      signal: AbortSignal.timeout(10000),
    });
    await result.body?.cancel().catch(() => {});
    const state = result.ok ? "accepted" : "failed";
    const finished = await admin.from("viewer_notification_campaigns").update({ state }).eq("id", id);
    if (finished.error) return json({ error: "Send status is pending. Check the report before retrying." }, 502);
    // Known FCM rejection: allow an immediate corrected retry of the
    // same text (the 60s broadcast cooldown still applies).
    if (!result.ok) await releaseDedupe();
    return result.ok ? json({ state, targeted, ...yangonQuietHours(),
      audience_basis: isTest ? "test_installation" : "opted_in_token_installations",
      delivery: isTest ? "token" : "topic_nca_viewers" })
      : json({ error: "Firebase rejected this notification." }, 502);
  } catch {
    // Ambiguous FCM outcome: terminal 'unknown' (never auto-retried under
    // this ID) instead of sticking in 'sending' forever.
    await admin.from("viewer_notification_campaigns")
      .update({ state: "unknown" }).eq("id", id).eq("state", "sending")
      .then(() => {}, () => {});
    return json({ error: "Send status is pending. Check the report before retrying.",
      state: "unknown" }, 502);
  }
});
