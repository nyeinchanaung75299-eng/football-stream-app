import { readLimitedBytes, readLimitedJson, readLimitedText } from './limited_body.mjs';
import { telegramApiFetch, isStaleFileIdError } from './telegram_api.mjs';
import { botCacheKind, releaseDurableClaim, claimDeliveryLease,
  releaseDeliveryLease, auditDelivery } from './telegram_apk_delivery.mjs';

const base = 'https://raw.githubusercontent.com/nyeinchanaung75299-eng/football-stream-app/feed/public/project-backup/';
// T10 owner decision (2026-12-21): the source backup is PRIVATE. The bot
// reads it first from authenticated Supabase Storage (private bucket,
// service-role only; bucket name overridable via PROJECT_BACKUP_BUCKET).
// The public feed copy is a legacy fallback used only while private
// storage has not been seeded yet; set PROJECT_BACKUP_PRIVATE_ONLY=1
// (and delete the feed copy) once it is. See
// docs/AUDIT2_OWNER_DECISIONS.md.
function backupSource(env) { // T-32: not exported (unused outside)
  const bucket = String(env?.PROJECT_BACKUP_BUCKET || 'project-backups');
  const privateOnly = env?.PROJECT_BACKUP_PRIVATE_ONLY === '1';
  const canPrivate = Boolean(env?.SUPABASE_URL && env?.SUPABASE_SERVICE_ROLE_KEY &&
    /^[a-z0-9][a-z0-9_-]{0,62}$/i.test(bucket));
  return { bucket, privateOnly, canPrivate };
}
async function fetchPrivateBackup(env, fetcher, bucket, name, limit, timeoutMs) {
  const url = env.SUPABASE_URL.replace(/\/+$/, '') +
    '/storage/v1/object/' + bucket + '/' + name;
  const response = await fetcher(url, {
    redirect: 'error',
    headers: { apikey: env.SUPABASE_SERVICE_ROLE_KEY,
      Authorization: 'Bearer ' + env.SUPABASE_SERVICE_ROLE_KEY },
    signal: AbortSignal.timeout(timeoutMs),
  });
  return read(response, limit);
}
const max = 45 * 1024 * 1024;
// T8: cooldown (claimed before any fetch), single-flight concurrency and
// Telegram file_id reuse keyed by manifest SHA, mirroring APK delivery.
// Durable via DB when env is passed; in-isolate fallback pre-migration.
const BACKUP_COOLDOWN_MS = 10 * 60 * 1000;
const backupLastSent = new Map(); // chatId -> timestamp
const backupFileIds = new Map(); // sha256 -> file_id
let backupInFlight = false;

export class BackupDeliveryError extends Error {
  constructor(code) { super(code); this.name = 'BackupDeliveryError'; this.code = code; }
}

async function read(response, limit) {
  if (!response.ok) throw Error('Backup unavailable');
  return readLimitedBytes(response, { limit, signal: AbortSignal.timeout(60000) });
}

async function durable(env, fetcher, path, init) {
  if (!env?.SUPABASE_URL || !env?.SUPABASE_SERVICE_ROLE_KEY) return null;
  try {
    return await fetcher(env.SUPABASE_URL.replace(/\/+$/, '') + '/rest/v1/' + path, {
      ...init,
      headers: { 'Content-Type': 'application/json',
        apikey: env.SUPABASE_SERVICE_ROLE_KEY,
        Authorization: 'Bearer ' + env.SUPABASE_SERVICE_ROLE_KEY,
        ...(init.headers || {}) },
      signal: AbortSignal.timeout(8000),
    });
  } catch (_) { return null; }
}

export async function sendProjectBackup({ chatId, token, fetcher = fetch, env = null, now = Date.now }) {
  if (!Number.isSafeInteger(chatId) || !token) throw Error('Invalid backup request');
  for (const [chat, at] of backupLastSent)
    if (now() - at > BACKUP_COOLDOWN_MS) backupLastSent.delete(chat);
  if (now() - (backupLastSent.get(chatId) || 0) < BACKUP_COOLDOWN_MS)
    throw new BackupDeliveryError('cooldown');
  if (backupInFlight) throw new BackupDeliveryError('busy'); // before claim (T3-3)
  backupInFlight = true; // T-33: set BEFORE any await (race fix)
  const lease = await claimDeliveryLease(env, fetcher, 'backup');
  if (lease === false) {
    backupInFlight = false;
    throw new BackupDeliveryError('busy');
  }
  const claim = await durable(env, fetcher, 'rpc/claim_bot_delivery', {
    method: 'POST',
    body: JSON.stringify({ p_kind: 'backup', p_chat_id: chatId,
      p_cooldown_seconds: BACKUP_COOLDOWN_MS / 1000 }),
  });
  if (claim?.ok && (await readLimitedText(claim, { limit: 4096 })).trim() === 'false') {
    backupInFlight = false;
    await releaseDeliveryLease(env, fetcher, 'backup', lease);
    throw new BackupDeliveryError('cooldown');
  }
  backupLastSent.set(chatId, now());
  try {
    const source = backupSource(env);
    let data = null;
    let fromPrivate = false;
    if (source.canPrivate) {
      try {
        data = await fetchPrivateBackup(env, fetcher, source.bucket,
          'source-latest.json', 8192, 15000);
        fromPrivate = true;
      } catch (_) {
        if (source.privateOnly) throw Error('Private backup unavailable');
      }
    } else if (source.privateOnly) {
      throw Error('Private backup unavailable');
    }
    if (!data) {
      data = await read(await fetcher(base + 'source-latest.json',
        { redirect: 'error', signal: AbortSignal.timeout(15000) }), 8192);
    } else if (!source.privateOnly && (() => {
      try {
        const at = Date.parse(JSON.parse(new TextDecoder().decode(data)).generated_at || '');
        return Number.isFinite(at) && now() - at > 7 * 86400000;
      } catch (_) { return true; }
    })()) {
      // T2-17: a stale private copy must not hide a fresher public one
      // (fresh private copy: public feed is not touched at all).
      try {
        const publicData = await read(await fetcher(base + 'source-latest.json',
          { redirect: 'error', signal: AbortSignal.timeout(15000) }), 8192);
        const privAt = Date.parse(JSON.parse(new TextDecoder().decode(data)).generated_at || '');
        const pubAt = Date.parse(JSON.parse(new TextDecoder().decode(publicData)).generated_at || '');
        if (Number.isFinite(pubAt) && (!Number.isFinite(privAt) || pubAt > privAt)) {
          data = publicData; fromPrivate = false;
        }
      } catch (_) { /* private copy still usable */ }
    }
    const manifest = JSON.parse(new TextDecoder().decode(data));
    if (!/^NCA-project-source(?:-[a-f0-9]{7,40})?\.zip$/.test(manifest.filename || '') ||
        manifest.scope !== 'source-and-recovery-instructions' ||
        !Number.isSafeInteger(manifest.size_bytes) || manifest.size_bytes <= 0 ||
        manifest.size_bytes > max || !/^[a-f0-9]{40}$/.test(manifest.source_commit) ||
        !/^[a-f0-9]{64}$/.test(manifest.sha256))
      throw Error('Invalid backup manifest');
    const generatedAt = Date.parse(manifest.generated_at || '');
    const ageDays = Number.isFinite(generatedAt)
      ? Math.max(0, Math.floor((now() - generatedAt) / 86400000)) : null;
    const caption = 'NCA project source backup\nCommit: ' + manifest.source_commit +
      (ageDays === null ? '' : '\nPublished: ' + ageDays + ' day(s) ago' +
        (ageDays > 7 ? ' ⚠️ stale — check the backup workflow' : '')) +
      '\nSHA-256 matches the published manifest. Includes source, migrations, ' +
      'build scripts and recovery instructions.\nDatabase data, secrets and ' +
      'signing keys are NOT included. Use /apk for signed app files.';
    const cacheKind = botCacheKind('backup', token);
    let fileId = backupFileIds.get(cacheKind + ':' + manifest.sha256);
    if (!fileId) {
      const cached = await durable(env, fetcher,
        'nca_bot_file_cache?select=file_id&kind=eq.' + cacheKind + '&sha256=eq.' +
        manifest.sha256 + '&limit=1', { method: 'GET' });
      if (cached?.ok) {
        const rows = await readLimitedJson(cached, { limit: 16384, fallback: null, allowArray: true });
        if (typeof rows?.[0]?.file_id === 'string') fileId = rows[0].file_id;
      }
    }
    if (fileId) {
      const resent = await telegramApiFetch(fetcher, token, 'sendDocument', {
        method: 'POST', headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ chat_id: chatId, caption, document: fileId }),
        signal: AbortSignal.timeout(30000),
      });
      const resentBody = await readLimitedJson(resent, { limit: 262144, fallback: null });
      if (resent.ok && resentBody?.ok === true) {
        backupFileIds.set(cacheKind + ':' + manifest.sha256, fileId);
        await auditDelivery(env, fetcher, chatId, 'backup_download',
          manifest.source_commit);
        return manifest;
      }
      if (resent.status === 403 || resentBody?.error_code === 403)
        throw new BackupDeliveryError('chat_blocked');
      if (!isStaleFileIdError(resent.status, resentBody))
        throw new BackupDeliveryError('telegram_upload_failed'); // T-6
      backupFileIds.delete(cacheKind + ':' + manifest.sha256);
      await durable(env, fetcher,
        'nca_bot_file_cache?kind=eq.' + cacheKind + '&sha256=eq.' + manifest.sha256,
        { method: 'DELETE' });
      fileId = null;
    }
    let bytes;
    try {
      bytes = fromPrivate
        ? await fetchPrivateBackup(env, fetcher, source.bucket,
            manifest.filename, manifest.size_bytes, 60000)
        : await read(await fetcher(base + manifest.filename,
            { redirect: 'error', signal: AbortSignal.timeout(60000) }),
            manifest.size_bytes);
    } catch (error) {
      // T2-17: private ZIP missing/corrupt -> public fallback (unless
      // the owner set private-only, which stays fail-closed).
      if (!fromPrivate || source.privateOnly) throw error;
      bytes = await read(await fetcher(base + manifest.filename,
        { redirect: 'error', signal: AbortSignal.timeout(60000) }),
        manifest.size_bytes);
    }
    const digest = Array.from(new Uint8Array(
      await crypto.subtle.digest('SHA-256', bytes)),
      x => x.toString(16).padStart(2, '0')).join('');
    if (bytes.length !== manifest.size_bytes || digest !== manifest.sha256 ||
        bytes[0] !== 80 || bytes[1] !== 75)
      throw Error('Backup integrity check failed');
    const body = new FormData();
    body.set('chat_id', String(chatId));
    body.set('document', new Blob([bytes], { type: 'application/zip' }), manifest.filename);
    body.set('caption', caption);
    const sent = await telegramApiFetch(fetcher, token, 'sendDocument',
      { method: 'POST', body, signal: AbortSignal.timeout(75000) });
    const sentBody = await readLimitedJson(sent, { limit: 262144, fallback: null });
    if (!sent.ok || sentBody?.ok !== true) throw Error('Backup upload failed');
    const newFileId = sentBody?.result?.document?.file_id;
    if (typeof newFileId === 'string' && newFileId) {
      backupFileIds.set(cacheKind + ':' + manifest.sha256, newFileId);
      await durable(env, fetcher, 'nca_bot_file_cache?on_conflict=kind,sha256', {
        method: 'POST',
        headers: { Prefer: 'resolution=merge-duplicates,return=minimal' },
        body: JSON.stringify({ kind: cacheKind, sha256: manifest.sha256,
          file_id: newFileId, updated_at: new Date().toISOString() }),
      });
    }
    await auditDelivery(env, fetcher, chatId, 'backup_download',
      manifest.source_commit);
    return manifest;
  } catch (error) {
    await auditDelivery(env, fetcher, chatId, 'backup_download_failed',
      error instanceof BackupDeliveryError ? error.code : 'error');
    if (!(error instanceof BackupDeliveryError && error.code === 'cooldown')) {
      backupLastSent.delete(chatId);
      await releaseDurableClaim(env, fetcher, 'backup', chatId); // T3-3
    }
    throw error;
  } finally {
    backupInFlight = false;
    await releaseDeliveryLease(env, fetcher, 'backup', lease);
  }
}
