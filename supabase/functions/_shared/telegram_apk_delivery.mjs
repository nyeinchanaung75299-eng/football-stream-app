// Deliver only the published, signed ARM64 NCA release from our fixed GitHub feed.
// This never accepts arbitrary URLs from a Telegram message or callback.
import { readLimitedBytes, readLimitedJson, readLimitedText } from "./limited_body.mjs";
import { telegramApiFetch, isStaleFileIdError } from "./telegram_api.mjs";
const RELEASE_BASE =
  "https://raw.githubusercontent.com/nyeinchanaung75299-eng/football-stream-app/feed/public/releases/";
const MAX_APK_BYTES = 45 * 1024 * 1024; // Below Telegram's 50 MB Bot API upload limit.

const RELEASES = Object.freeze({
  viewer: {
    label: "NCA Viewer",
    manifest: "latest.json",
    apk: "NCA-arm64-v8a-latest.apk",
    filename: "NCA-Viewer-arm64.apk",
  },
  admin: {
    label: "NCA Admin",
    manifest: "admin-latest.json",
    apk: "NCA-admin-arm64-v8a-latest.apk",
    filename: "NCA-Admin-arm64.apk",
  },
});

const hex = bytes => Array.from(new Uint8Array(bytes), value =>
  value.toString(16).padStart(2, "0")).join("");

export class ReleaseDeliveryError extends Error {
  constructor(code) {
    super(code);
    this.name = "ReleaseDeliveryError";
    this.code = code;
  }
}

// Per-isolate abuse controls (Backend-15): one upload per release is
// reused via Telegram file_id, repeat requests cool down per chat, and
// concurrent 45MB downloads/uploads are capped.
const apkFileIds = new Map(); // kind:sha256 -> file_id
const apkLastSent = new Map(); // kind:chatId -> timestamp
function pruneApkMaps(nowMs) {
  for (const [key, at] of apkLastSent) if (nowMs - at > APK_CHAT_COOLDOWN_MS) apkLastSent.delete(key);
  while (apkLastSent.size > 4096) apkLastSent.delete(apkLastSent.keys().next().value);
  while (apkFileIds.size > 32) apkFileIds.delete(apkFileIds.keys().next().value);
}
let apkUploadsInFlight = 0;
const APK_CHAT_COOLDOWN_MS = 2 * 60 * 1000;
// T3-31: one 45MB buffer at a time bounds Edge memory.
const APK_MAX_CONCURRENT_UPLOADS = 1;
const highestBuildSeen = new Map(); // kind -> build (rollback guard)

// T7: optional durable controls. When the caller passes env, cooldown is
// claimed atomically in the DB (cross-isolate) and Telegram file_ids are
// persisted per release SHA. Any DB failure falls back to the in-isolate
// controls so delivery still works pre-migration.
async function durableClaim(env, fetcher, kind, chatId) {
  if (!env?.SUPABASE_URL || !env?.SUPABASE_SERVICE_ROLE_KEY) return null;
  try {
    const response = await fetcher(
      env.SUPABASE_URL.replace(/\/+$/, "") + "/rest/v1/rpc/claim_bot_delivery", {
        method: "POST",
        headers: { "Content-Type": "application/json",
          apikey: env.SUPABASE_SERVICE_ROLE_KEY,
          Authorization: "Bearer " + env.SUPABASE_SERVICE_ROLE_KEY },
        body: JSON.stringify({ p_kind: "apk_" + kind, p_chat_id: chatId,
          p_cooldown_seconds: APK_CHAT_COOLDOWN_MS / 1000 }),
        signal: AbortSignal.timeout(8000),
      });
    if (!response.ok) { await response.body?.cancel().catch(() => {}); return null; }
    const claimBody = (await readLimitedText(response, { limit: 4096 })).trim();
    return claimBody === "true" ? true : claimBody === "false" ? false : null;
  } catch (_) { return null; }
}
// T3-3: release the durable cooldown when delivery did not happen, so a
// transient failure/busy does not lock the user out. Best effort: the
// RPC is additive (migration audit3); pre-migration it simply no-ops.
export async function releaseDurableClaim(env, fetcher, kind, chatId) {
  if (!env?.SUPABASE_URL || !env?.SUPABASE_SERVICE_ROLE_KEY) return;
  try {
    const response = await fetcher(
      env.SUPABASE_URL.replace(/\/+$/, "") + "/rest/v1/rpc/release_bot_delivery", {
        method: "POST",
        headers: { "Content-Type": "application/json",
          apikey: env.SUPABASE_SERVICE_ROLE_KEY,
          Authorization: "Bearer " + env.SUPABASE_SERVICE_ROLE_KEY },
        body: JSON.stringify({ p_kind: kind, p_chat_id: chatId }),
        signal: AbortSignal.timeout(8000),
      });
    await response.body?.cancel().catch(() => {});
  } catch (_) { /* cooldown expiry remains the fallback */ }
}
// T3-2: file_id values are bot-specific; scope the cache kind by the
// (public) bot id prefix of the token so a bot/token change cannot
// resurrect another bot's stale ids.
export function botCacheKind(prefix, token) {
  const botId = String(token || "").split(":")[0];
  return /^[0-9]{5,20}$/.test(botId) ? prefix + "_" + botId : prefix;
}
async function durableFileId(env, fetcher, kind, sha, fileId) {
  if (!env?.SUPABASE_URL || !env?.SUPABASE_SERVICE_ROLE_KEY) return null;
  const base = env.SUPABASE_URL.replace(/\/+$/, "") + "/rest/v1/nca_bot_file_cache";
  const headers = { "Content-Type": "application/json",
    apikey: env.SUPABASE_SERVICE_ROLE_KEY,
    Authorization: "Bearer " + env.SUPABASE_SERVICE_ROLE_KEY };
  try {
    if (fileId === false) { // T3-2: evict a stale cached id
      const res = await fetcher(base + "?kind=eq." + kind + "&sha256=eq." + sha,
        { method: "DELETE", headers, signal: AbortSignal.timeout(8000) });
      await res.body?.cancel().catch(() => {});
      return null;
    }
    if (fileId) {
      await fetcher(base + "?on_conflict=kind,sha256", { method: "POST",
        headers: { ...headers, Prefer: "resolution=merge-duplicates,return=minimal" },
        body: JSON.stringify({ kind, sha256: sha, file_id: fileId,
          updated_at: new Date().toISOString() }),
        signal: AbortSignal.timeout(8000) });
      return fileId;
    }
    const response = await fetcher(base + "?select=file_id&kind=eq." + kind +
      "&sha256=eq." + sha + "&limit=1", { headers, signal: AbortSignal.timeout(8000) });
    if (!response.ok) { await response.body?.cancel().catch(() => {}); return null; }
    const rows = await readLimitedJson(response, { limit: 16384, fallback: null, allowArray: true });
    return Array.isArray(rows) && typeof rows[0]?.file_id === "string"
      ? rows[0].file_id : null;
  } catch (_) { return null; }
}


// T9: the manifest+APK both live on the feed branch, so SHA-256 alone
// only proves internal consistency. When the owner provisions an
// Ed25519 keypair (docs/BACKEND_OPS_CHECKLIST.md), CI signs each
// manifest (scripts/sign_release_manifest.py) and the bot verifies the
// detached signature against the public key pinned in its environment
// before trusting the hash. Without the env key, behaviour is unchanged
// and the caption stays softened. An optional signing-cert pin is
// checked against the manifest field written by the publish job.
function base64Bytes(value) {
  const binary = atob(String(value).trim());
  return Uint8Array.from(binary, char => char.charCodeAt(0));
}
export async function verifyManifestSignature(env, fetcher, release, manifestBytes) {
  const publicKey = env?.NCA_RELEASE_MANIFEST_PUBLIC_KEY;
  if (!publicKey) return false;
  const response = await fetcher(RELEASE_BASE + release.manifest + ".sig", {
    headers: { Accept: "text/plain" },
    cache: "no-store",
    redirect: "error",
    signal: AbortSignal.timeout(15000),
  });
  if (!response.ok) throw new ReleaseDeliveryError("manifest_unverified");
  const signature = base64Bytes(
    await readLimitedText(response, { limit: 4096 }));
  let key;
  try {
    key = await crypto.subtle.importKey(
      "spki", base64Bytes(publicKey), { name: "Ed25519" }, false, ["verify"]);
  } catch (_) {
    throw new ReleaseDeliveryError("manifest_unverified");
  }
  const valid = await crypto.subtle.verify(
    { name: "Ed25519" }, key, signature, manifestBytes);
  if (!valid) throw new ReleaseDeliveryError("manifest_unverified");
  return true;
}

// T2-5: cross-isolate single-flight lease (DB RPC, migration
// next_telegram). Returns claim id, false=busy, null=unavailable
// (pre-migration: caller falls back to the in-isolate guard).
export async function claimDeliveryLease(env, fetcher, kind, seconds = 180) {
  if (!env?.SUPABASE_URL || !env?.SUPABASE_SERVICE_ROLE_KEY) return null;
  const claim = crypto.randomUUID();
  try {
    const response = await fetcher(
      env.SUPABASE_URL.replace(/\/+$/, "") + "/rest/v1/rpc/claim_bot_delivery_lease", {
        method: "POST",
        headers: { "Content-Type": "application/json",
          apikey: env.SUPABASE_SERVICE_ROLE_KEY,
          Authorization: "Bearer " + env.SUPABASE_SERVICE_ROLE_KEY },
        body: JSON.stringify({ p_kind: kind, p_claim: claim, p_seconds: seconds }),
        signal: AbortSignal.timeout(8000),
      });
    if (!response.ok) { await response.body?.cancel().catch(() => {}); return null; }
    const body = (await readLimitedText(response, { limit: 4096 })).trim();
    return body === "true" ? claim : body === "false" ? false : null;
  } catch (_) { return null; }
}
export async function releaseDeliveryLease(env, fetcher, kind, claim) {
  if (!claim || !env?.SUPABASE_URL || !env?.SUPABASE_SERVICE_ROLE_KEY) return;
  try {
    const response = await fetcher(
      env.SUPABASE_URL.replace(/\/+$/, "") + "/rest/v1/rpc/release_bot_delivery_lease", {
        method: "POST",
        headers: { "Content-Type": "application/json",
          apikey: env.SUPABASE_SERVICE_ROLE_KEY,
          Authorization: "Bearer " + env.SUPABASE_SERVICE_ROLE_KEY },
        body: JSON.stringify({ p_kind: kind, p_claim: claim }),
        signal: AbortSignal.timeout(8000),
      });
    await response.body?.cancel().catch(() => {});
  } catch (_) { /* lease expiry is the fallback */ }
}
// T-33: audit APK/backup downloads (success + failure), no secrets.
export async function auditDelivery(env, fetcher, chatId, action, target) {
  if (!env?.SUPABASE_URL || !env?.SUPABASE_SERVICE_ROLE_KEY) return;
  try {
    const response = await fetcher(
      env.SUPABASE_URL.replace(/\/+$/, "") + "/rest/v1/nca_bot_audit", {
        method: "POST",
        headers: { "Content-Type": "application/json",
          apikey: env.SUPABASE_SERVICE_ROLE_KEY,
          Authorization: "Bearer " + env.SUPABASE_SERVICE_ROLE_KEY,
          Prefer: "return=minimal" },
        body: JSON.stringify({ chat_id: chatId, actor_id: chatId,
          action: String(action).slice(0, 64),
          target_id: String(target || "").slice(0, 150) }),
        signal: AbortSignal.timeout(8000),
      });
    await response.body?.cancel().catch(() => {});
  } catch (_) { /* audit never blocks delivery */ }
}

export async function sendTelegramReleaseApk({ kind, chatId, token, fetcher = fetch, now = Date.now, env = null, lang = 'en' }) {
  const release = RELEASES[kind];
  if (!release || !Number.isSafeInteger(chatId) || !token)
    throw new ReleaseDeliveryError("invalid_request");
  pruneApkMaps(now());
  const chatKey = kind + ":" + chatId;
  if (now() - (apkLastSent.get(chatKey) || 0) < APK_CHAT_COOLDOWN_MS)
    throw new ReleaseDeliveryError("cooldown");
  const durable = await durableClaim(env, fetcher, kind, chatId);
  if (durable === false) throw new ReleaseDeliveryError("cooldown");
  // Claim the in-isolate cooldown BEFORE any fetch (T7) so parallel
  // same-chat requests cannot all pass; released on failure below.
  apkLastSent.set(chatKey, now());
  const lease = await claimDeliveryLease(env, fetcher, "apk_" + kind);
  if (lease === false) {
    apkLastSent.delete(chatKey);
    await releaseDurableClaim(env, fetcher, "apk_" + kind, chatId);
    throw new ReleaseDeliveryError("busy");
  }
  try {
    const result = await deliverApk({ kind, chatId, token, fetcher, now, env, release, chatKey, lang });
    await auditDelivery(env, fetcher, chatId, "apk_download_" + kind,
      "v" + result.version + " build " + result.build);
    return result;
  } catch (error) {
    await auditDelivery(env, fetcher, chatId, "apk_download_failed_" + kind,
      error instanceof ReleaseDeliveryError ? error.code : "error");
    if (apkLastSent.get(chatKey) !== undefined &&
        !(error instanceof ReleaseDeliveryError && error.code === "cooldown"))
      apkLastSent.delete(chatKey);
    // T3-3: durable claim follows the same rule (busy/failed != sent).
    if (!(error instanceof ReleaseDeliveryError && error.code === "cooldown"))
      await releaseDurableClaim(env, fetcher, "apk_" + kind, chatId);
    throw error;
  } finally {
    await releaseDeliveryLease(env, fetcher, "apk_" + kind, lease);
  }
}

async function deliverApk({ kind, chatId, token, fetcher, now, env, release, chatKey, lang = 'en' }) {

  const manifestResponse = await fetcher(RELEASE_BASE + release.manifest, {
    headers: { Accept: "application/json" },
    cache: "no-store",
    redirect: "error",
    signal: AbortSignal.timeout(15000),
  });
  if (!manifestResponse.ok) throw new ReleaseDeliveryError("manifest_unavailable");
  const manifestBytes = await readLimitedBytes(manifestResponse, { limit: 8192 });
  let manifest = null;
  try { manifest = JSON.parse(new TextDecoder().decode(manifestBytes)); } catch (_) {}
  const manifestVerified = await verifyManifestSignature(
    env, fetcher, release, manifestBytes);
  const expectedCert = env?.NCA_EXPECTED_SIGNING_CERT_SHA256?.toLowerCase();
  if (expectedCert && manifest?.signing_cert_sha256?.toLowerCase() !== expectedCert)
    throw new ReleaseDeliveryError("manifest_unverified");
  const apkUrl = RELEASE_BASE + release.apk;
  const size = manifest?.size_bytes;
  if (!manifest || manifest.apk_url !== apkUrl ||
      manifest.abi !== "arm64-v8a" ||
      !/^[a-f0-9]{64}$/i.test(manifest.sha256 || "") ||
      !Number.isSafeInteger(size) || size <= 0 || size > MAX_APK_BYTES ||
      !Number.isSafeInteger(manifest.build_number) || manifest.build_number <= 0 ||
      !/^\d+\.\d+\.\d+$/.test(manifest.version_name || "") ||
      (kind === "admin" && manifest.app !== "nca_admin")) {
    throw new ReleaseDeliveryError("invalid_release");
  }

  // T3-31: rollback / freshness guards. A feed rollback to an older
  // build than this isolate already delivered, a build below the
  // owner-set floor, or a manifest dated in the future is refused.
  const floor = Number(env?.[kind === "admin" ? "NCA_MIN_ADMIN_BUILD" : "NCA_MIN_VIEWER_BUILD"]);
  if ((Number.isSafeInteger(floor) && floor > 0 && manifest.build_number < floor) ||
      manifest.build_number < (highestBuildSeen.get(kind) || 0))
    throw new ReleaseDeliveryError("stale_release");
  const publishedAt = Date.parse(manifest.published_at || "");
  if (manifest.published_at && (!Number.isFinite(publishedAt) ||
      publishedAt > now() + 86400000))
    throw new ReleaseDeliveryError("invalid_release");
  // T2-4: highestBuildSeen advances only after successful delivery
  // (below), so a failed attempt cannot poison the rollback guard.
  const ageDays = Number.isFinite(publishedAt)
    ? Math.max(0, Math.floor((now() - publishedAt) / 86400000)) : null;
  // T-31: whole caption follows viewer language, not only last line.
  const my = lang === 'my';
  const caption = "📦 " + release.label + " v" + manifest.version_name +
    "\nARM64 • Build " + manifest.build_number +
    (manifestVerified
      ? (my ? "\nRelease manifest signature စစ်ပြီး၊ SHA-256 ကိုက်ညီပါသည်။\n"
            : "\nRelease manifest signature verified; SHA-256 matches.\n")
      : (my ? "\nSHA-256 သည် NCA release feed manifest နှင့် ကိုက်ညီပါသည်။\n"
            : "\nSHA-256 matches the NCA release feed manifest.\n")) +
    // T2-18: stale-release warning in the caption.
    (ageDays === null ? "" : (my
      ? ageDays + " ရက်အကြာက ထုတ်ထားသည်" +
        (ageDays > 7 ? " ⚠️ ကြာနေပြီ — build အသစ် ရှိနိုင်ပါသည်" : "") + "။\n"
      : "Published " + ageDays + " day(s) ago" +
        (ageDays > 7 ? " ⚠️ stale — a newer build may exist" : "") + ".\n")) +
    (lang === 'my'
      ? "လက်ရှိ app ပေါ် install လုပ်လျှင် signing certificate တူမှသာ ရပါမည်။"
      : "Install over an existing app only when its signing certificate matches.");
  // Reuse Telegram's stored copy for this exact verified release instead
  // of downloading and re-uploading up to 45MB per request.
  const cacheKind = botCacheKind("apk_" + kind, token);
  const cachedFileId = apkFileIds.get(cacheKind + ":" + manifest.sha256.toLowerCase()) ||
    await durableFileId(env, fetcher, cacheKind, manifest.sha256.toLowerCase());
  if (cachedFileId) {
    const resent = await telegramApiFetch(fetcher, token, "sendDocument", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ chat_id: chatId, caption, document: cachedFileId }),
      signal: AbortSignal.timeout(30000),
    });
    const resentBody = await readLimitedJson(resent, { limit: 262144, fallback: null });
    if (resent.ok && resentBody?.ok === true) {
      highestBuildSeen.set(kind, Math.max(highestBuildSeen.get(kind) || 0, manifest.build_number));
      apkFileIds.set(cacheKind + ":" + manifest.sha256.toLowerCase(), cachedFileId);
      apkLastSent.set(chatKey, now());
      return { version: manifest.version_name, build: manifest.build_number, reused: true };
    }
    if (resent.status === 403 || resentBody?.error_code === 403)
      throw new ReleaseDeliveryError("chat_blocked");
    // T-6: evict ONLY on definitive stale-file_id; 429/5xx keep cache.
    if (!isStaleFileIdError(resent.status, resentBody))
      throw new ReleaseDeliveryError("telegram_upload_failed");
    apkFileIds.delete(cacheKind + ":" + manifest.sha256.toLowerCase());
    await durableFileId(env, fetcher, cacheKind, manifest.sha256.toLowerCase(), false);
  }
  if (apkUploadsInFlight >= APK_MAX_CONCURRENT_UPLOADS)
    throw new ReleaseDeliveryError("busy");
  apkUploadsInFlight += 1;
  try {
  // Never post an unverified/mismatched binary to Telegram.
  const apkResponse = await fetcher(apkUrl, {
    headers: { Accept: "application/octet-stream" },
    cache: "no-store",
    redirect: "error",
    signal: AbortSignal.timeout(60000),
  });
  if (!apkResponse.ok) throw new ReleaseDeliveryError("apk_unavailable");
  const reportedSize = Number(apkResponse.headers.get("content-length"));
  if (reportedSize > MAX_APK_BYTES || (reportedSize > 0 && reportedSize !== size))
    throw new ReleaseDeliveryError("size_mismatch");
  // Exact-size streaming read (B2-08): never buffer past the manifest size,
  // so a chunked/lying-length body cannot OOM the function.
  let bytes;
  try { bytes = await readLimitedBytes(apkResponse, { limit: size, signal: AbortSignal.timeout(60000) }); }
  catch { throw new ReleaseDeliveryError("size_mismatch"); }
  if (bytes.byteLength !== size) throw new ReleaseDeliveryError("size_mismatch");
  const sha = hex(await crypto.subtle.digest("SHA-256", bytes));
  if (sha !== manifest.sha256.toLowerCase())
    throw new ReleaseDeliveryError("sha_mismatch");

  const form = new FormData();
  form.set("chat_id", String(chatId));
  form.set("caption", caption);
  form.set("document", new Blob([bytes], {
    type: "application/vnd.android.package-archive",
  }), release.filename);

  // Sending APK by URL is not supported reliably by Telegram Bot API.
  // Upload multipart bytes instead. Telegram stores the resulting document.
  const sent = await telegramApiFetch(fetcher, token, "sendDocument", {
    method: "POST",
    body: form,
    signal: AbortSignal.timeout(75000),
  });
  const sentBody = await readLimitedJson(sent, { limit: 262144, fallback: null });
  if (!sent.ok || sentBody?.ok !== true)
    throw new ReleaseDeliveryError("telegram_upload_failed");
  const fileId = sentBody?.result?.document?.file_id;
  if (typeof fileId === "string" && fileId) {
    apkFileIds.set(cacheKind + ":" + manifest.sha256.toLowerCase(), fileId);
    await durableFileId(env, fetcher, cacheKind, manifest.sha256.toLowerCase(), fileId);
  }
  highestBuildSeen.set(kind, Math.max(highestBuildSeen.get(kind) || 0, manifest.build_number));
  apkLastSent.set(chatKey, now());
  return { version: manifest.version_name, build: manifest.build_number, reused: false };
  } finally {
    apkUploadsInFlight -= 1;
  }
}
