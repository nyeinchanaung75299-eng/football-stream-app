// Publish GitHub repository-tree metadata to the feed mirror (B2-36).
// A partial run must never overwrite a good mirror with missing trees:
// failed repositories retain their previous tree (marked stale) when a
// recent mirror is available, the run is labelled partial, and when the
// previous mirror cannot be read at all a partial result is refused so
// the existing mirror stays untouched.
import { open, rename, unlink } from 'node:fs/promises';
import { pathToFileURL } from 'node:url';
import { REPOSITORY_TREE_SOURCES } from '../supabase/functions/_shared/repository_trees.mjs';

// jbuc50/api1event moved its export to a private repo on 2026-12-15 and the
// source is disabled; do not mirror its now-empty tree.
export const PREVIOUS_MIRROR_URL =
  'https://raw.githubusercontent.com/nyeinchanaung75299-eng/football-stream-app/feed/public/repository-trees.json';
export const MAX_TREE_BYTES = 8 * 1024 * 1024;
export const MAX_PREVIOUS_BYTES = 8 * 1024 * 1024; // B3-61 output can exceed old cap
export const RETAIN_MAX_AGE_MS = 6 * 60 * 60000;
const RETRY_STATUSES = new Set([403, 429, 502, 503, 504]);
const MAX_RETRY_AFTER_MS = 15000;

export async function readBoundedJson(response, limit) {
  const declared = Number(response.headers.get('content-length') || 0);
  if (Number.isFinite(declared) && declared > limit) {
    await response.body?.cancel().catch(() => {});
    throw Error('Response exceeds size limit');
  }
  if (!response.body) throw Error('Response has no body');
  const reader = response.body.getReader();
  const chunks = [];
  let size = 0;
  try {
    for (;;) {
      const { done, value } = await reader.read();
      if (done) break;
      size += value.length;
      if (size > limit) throw Error('Response exceeds size limit');
      chunks.push(value);
    }
  } finally {
    await reader.cancel().catch(() => {});
  }
  const bytes = new Uint8Array(size);
  let offset = 0;
  for (const chunk of chunks) { bytes.set(chunk, offset); offset += chunk.length; }
  return JSON.parse(new TextDecoder().decode(bytes));
}

function retryDelayMs(response, attempt) {
  const retryAfter = response?.headers.get('retry-after');
  if (retryAfter !== null && retryAfter !== undefined && /^\d+$/.test(retryAfter.trim())) {
    return Number(retryAfter) * 1000;
  }
  return 350 * 2 ** attempt;
}

export async function fetchTree(repo, { fetcher = fetch, token, sleep } = {}) {
  const wait = sleep || (ms => new Promise(resolve => setTimeout(resolve, ms)));
  const url = 'https://api.github.com/repos/' + repo + '/git/trees/HEAD?recursive=1';
  const headers = {
    Accept: 'application/vnd.github+json',
    ...(token ? { Authorization: 'Bearer ' + token } : {}),
  };
  for (let attempt = 0; attempt < 3; attempt++) {
    let response;
    try {
      response = await fetcher(url, { headers, redirect: 'error', signal: AbortSignal.timeout(10000) });
    } catch (error) {
      if (attempt === 2) throw error;
      await wait(350 * 2 ** attempt);
      continue;
    }
    if (attempt === 2 || !RETRY_STATUSES.has(response.status)) return response;
    const delay = retryDelayMs(response, attempt);
    await response.body?.cancel().catch(() => {});
    // A reset far in the future will not clear inside this run; retain the
    // previous tree instead of burning the workflow timeout.
    if (delay > MAX_RETRY_AFTER_MS) {
      return new Response('', { status: response.status });
    }
    await wait(delay);
  }
  throw Error('GitHub tree unavailable');
}

function validTree(entry) {
  return entry && !entry.truncated && /^[a-f\d]{40}$/.test(entry.sha || '') &&
    Array.isArray(entry.tree) && entry.tree.length <= 5000;
}

export async function loadPrevious({ fetcher = fetch, url = PREVIOUS_MIRROR_URL } = {}) {
  let response;
  try {
    response = await fetcher(url, {
      headers: { Accept: 'application/json' },
      redirect: 'error',
      signal: AbortSignal.timeout(10000),
    });
  } catch {
    return { kind: 'unavailable' };
  }
  if (response.status === 404) {
    await response.body?.cancel().catch(() => {});
    return { kind: 'missing' };
  }
  if (!response.ok) {
    await response.body?.cancel().catch(() => {});
    return { kind: 'unavailable' };
  }
  try {
    const data = await readBoundedJson(response, MAX_PREVIOUS_BYTES);
    if (!data || typeof data !== 'object' || !data.repositories ||
        typeof data.repositories !== 'object' || Array.isArray(data.repositories)) {
      return { kind: 'unavailable' };
    }
    return { kind: 'ok', data };
  } catch {
    return { kind: 'unavailable' };
  }
}

async function writeAtomic(target, text) {
  const temporary = target + '.tmp';
  const handle = await open(temporary, 'w');
  try {
    await handle.writeFile(text);
    await handle.sync();
  } finally {
    await handle.close();
  }
  try {
    await rename(temporary, target);
  } catch (error) {
    await unlink(temporary).catch(() => {});
    throw error;
  }
}

export async function publishRepositoryTrees({
  target,
  sources = [...new Set(REPOSITORY_TREE_SOURCES)],
  fetcher = fetch,
  token = process.env.GH_TOKEN,
  sleep,
  now = Date.now(),
  previousUrl = PREVIOUS_MIRROR_URL,
  log = console,
} = {}) {
  if (!target) throw Error('Output path required');
  const previous = await loadPrevious({ fetcher, url: previousUrl });
  const previousAge = previous.kind === 'ok'
    ? now - Date.parse(previous.data.fetched_at || '')
    : NaN;
  const retainUsable = previous.kind === 'ok' &&
    Number.isFinite(previousAge) && previousAge >= -60000 && previousAge <= RETAIN_MAX_AGE_MS;

  const repositories = {};
  const failures = [];
  await Promise.all(sources.map(async repo => {
    let status = 503;
    try {
      const response = await fetchTree(repo, { fetcher, token, sleep });
      if (response.status === 404) {
        await response.body?.cancel().catch(() => {});
        repositories[repo] = { status: 404 };
        return;
      }
      if (!response.ok) {
        status = response.status;
        await response.body?.cancel().catch(() => {});
        throw Error('GitHub HTTP ' + status);
      }
      const data = await readBoundedJson(response, MAX_TREE_BYTES);
      if (!validTree(data)) throw Error('Incomplete repository metadata');
      repositories[repo] = {
        sha: data.sha,
        fetched_at: new Date(now).toISOString(), // B2-22 per-repo stamp
        truncated: false,
        tree: data.tree
          .filter(row => row && row.type === 'blob' && typeof row.path === 'string')
          .map(({ path, type, sha, size }) => ({ path, type, sha, size })),
      };
      return;
    } catch {
      // Fall through to retention / partial handling below.
    }
    const retained = retainUsable ? previous.data.repositories[repo] : null;
    if (validTree(retained)) {
      repositories[repo] = {
        ...retained,
        stale: true,
        retained_from: previous.data.fetched_at,
      };
      failures.push({ repository: repo, status, retained: true });
      return;
    }
    repositories[repo] = { status };
    failures.push({ repository: repo, status, retained: false });
  }));

  if (!Object.values(repositories).some(entry => entry.sha)) {
    throw Error('No GitHub repository returned a valid tree');
  }
  const unretained = failures.filter(failure => !failure.retained);
  if (unretained.length && previous.kind === 'unavailable') {
    // A good mirror may exist but could not be read; publishing this
    // partial result would overwrite it. Keep the existing mirror.
    throw Error(
      'Partial repository metadata and previous mirror unavailable; keeping existing mirror (' +
      unretained.map(failure => failure.repository).join(', ') + ')');
  }

  const metadata = {
    fetched_at: new Date(now).toISOString(),
    partial: failures.length > 0,
    failures,
    repositories,
  };
  await writeAtomic(target, JSON.stringify(metadata));
  log.log('Published metadata for ' + (sources.length - failures.length) +
    ' of ' + sources.length + ' repositories' + (failures.length ? ' (partial)' : '') + '.');
  for (const failure of failures) {
    log.warn(failure.repository + ': GitHub HTTP ' + failure.status +
      (failure.retained ? ' (previous tree retained)' : ''));
  }
  return metadata;
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  await publishRepositoryTrees({ target: process.argv[2] });
}
