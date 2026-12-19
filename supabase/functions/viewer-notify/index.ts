import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient, type SupabaseClient } from "jsr:@supabase/supabase-js@2";
import { importPKCS8, SignJWT } from "npm:jose@6.1.3";

const project = "nca-admin";
const uuid = /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-client-info",
};
const json = (data: unknown, status = 200) =>
  Response.json(data, { status, headers: { ...cors, "Cache-Control": "no-store" } });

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
  if (!response.ok) throw new Error("Google authentication failed");
  const result = await response.json();
  if (typeof result.access_token !== "string") throw new Error("Google authentication failed");
  if (typeof result.expires_in === "number" && result.expires_in > 60) {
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
  while (true) {
    const { value, done } = await reader.read();
    if (done) break;
    bytes += value.byteLength;
    if (bytes > 8192) {
      await reader.cancel();
      throw new Error("Input too large");
    }
    text += decoder.decode(value, { stream: true });
  }
  const body = JSON.parse(text + decoder.decode());
  if (typeof body !== "object" || body === null || Array.isArray(body)) throw new Error("Invalid input");
  return body;
}

let lastDeliveryRefreshAt = 0;
const DELIVERY_REFRESH_COOLDOWN_MS = 15 * 60 * 1000;
async function refreshDelivery(admin: SupabaseClient, account: Account) {
  if (Date.now() - lastDeliveryRefreshAt < DELIVERY_REFRESH_COOLDOWN_MS) {
    return json({ error: "Delivery data was refreshed recently. Try again later.",
      retry_after_seconds: Math.ceil(
        (DELIVERY_REFRESH_COOLDOWN_MS - (Date.now() - lastDeliveryRefreshAt)) / 1000) }, 429);
  }
  const table = Deno.env.get("NCA_FCM_BIGQUERY_TABLE") ?? "";
  if (!/^nca-admin\.[a-zA-Z0-9_]+\.[a-zA-Z0-9_]+$/.test(table)) {
    return json({ error: "Firebase delivery export is not configured. Open counts remain available." }, 503);
  }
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
  if (!response.ok) return json({ error: "Could not read Firebase delivery data." }, 502);
  const rows = await response.json();
  if (!rows.jobComplete) return json({ error: "Delivery data is still loading. Refresh later." }, 503);
  lastDeliveryRefreshAt = Date.now();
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
    if (outcome.error) return json({ error: "Delivery report could not be saved." }, 502);
    refreshed++;
  }
  return json({ refreshed });
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: cors });
  if (req.method !== "POST") return json({ error: "Use POST" }, 405);
  const authorization = req.headers.get("Authorization") ?? "";
  if (!/^Bearer [\w.-]+$/.test(authorization) || authorization.length > 12000) {
    return json({ error: "Sign in as Admin" }, 401);
  }
  const base = Deno.env.get("SUPABASE_URL")!;
  const client = createClient(base, Deno.env.get("SUPABASE_ANON_KEY")!, {
    global: { headers: { Authorization: authorization } },
  });
  const { data: actor, error: authError } = await client.rpc("nca_admin_profile_id")
    .abortSignal(AbortSignal.timeout(8000));
  if (authError || typeof actor !== "string" || !uuid.test(actor)) {
    return json({ error: "Admin access required" }, 403);
  }
  let input;
  try {
    input = await readBody(req);
  } catch {
    return json({ error: "Invalid notification request" }, 400);
  }
  const admin = createClient(base, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
  if (input.action === "preview_audience") {
    const { data, error } = await admin.rpc("viewer_push_audience")
      .abortSignal(AbortSignal.timeout(8000));
    const count = Number(data?.count);
    if (error || !Number.isSafeInteger(count) || count < 0) {
      return json({ error: "Could not read notification audience." }, 502);
    }
    return json({ count });
  }
  const account = accountFromEnvironment();
  if (!account) return json({ error: "Firebase push sender is not configured." }, 503);
  if (input.action === "refresh_delivery") {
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
          !url.hostname || url.username || url.password) {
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

  const audience = await admin.rpc("viewer_push_audience", {
    p_test_installation: testInstallation ?? null,
  }).abortSignal(AbortSignal.timeout(8000));
  if (audience.error) return json({ error: "Could not read notification audience." }, 502);
  const targeted = Number(audience.data?.count);
  const isTest = typeof testInstallation === "string";
  if (!Number.isSafeInteger(targeted) || targeted < 1 ||
      (isTest && typeof audience.data?.test_token !== "string")) {
    return json({ error: isTest ? "Enable announcements on the test device first." : "No devices opted in yet." }, 400);
  }
  let token: string;
  try {
    token = await accessToken(account, "https://www.googleapis.com/auth/firebase.messaging");
  } catch {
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
  if (saved.error?.code === "23505") return json({ state: "sending", duplicate: true });
  if (saved.error) return json({ error: "Could not record the notification." }, 502);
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
          notification: {
            channel_id: "nca_viewer_announcements",
            icon: "nca_icon",
          },
        },
        data: { campaign_id: id, destination },
        fcm_options: { analytics_label: "nca_" + id },
      } }),
      signal: AbortSignal.timeout(10000),
    });
    const state = result.ok ? "accepted" : "failed";
    const finished = await admin.from("viewer_notification_campaigns").update({ state }).eq("id", id);
    if (finished.error) return json({ error: "Send status is pending. Check the report before retrying." }, 502);
    return result.ok ? json({ state, targeted }) : json({ error: "Firebase rejected this notification." }, 502);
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
