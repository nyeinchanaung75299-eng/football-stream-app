// Shared fetch/JSONP helpers (B3-59): one copy for soco-links and
// source-match-list so provider fixes land once.
import { publicSourceUrlMedia } from './darkbyte_catalog.mjs';
import { readLimitedText } from './limited_body.mjs';

export async function fetchPublicText(url, options = {}) {
  const { timeoutMs = 10000, fetcher = fetch } =
    typeof options === 'number' ? { timeoutMs: options } : options;
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  try {
    let target = publicSourceUrlMedia(url);
    if (!target) throw new Error('Source address is unavailable.');
    for (let hop = 0; hop <= 4; hop++) {
      const response = await fetcher(target.href, {
        headers: {
          Accept: 'application/javascript,application/json,text/html,text/plain,*/*',
          'User-Agent': 'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 Chrome/124 Mobile Safari/537.36 NCA-Admin/9.8',
          'Accept-Language': 'en-US,en;q=0.9',
        },
        redirect: 'manual',
        signal: controller.signal,
      });
      if ([301, 302, 303, 307, 308].includes(response.status)) {
        const location = response.headers.get('Location');
        await response.body?.cancel().catch(() => {});
        target = location ? publicSourceUrlMedia(new URL(location, target).href) : null;
        if (!target || hop === 4) throw new Error('Source redirect is unavailable.');
        continue;
      }
      if (!response.ok) throw new Error(`Source returned HTTP ${response.status}.`);
      return await readLimitedText(response, { limit: 6 * 1024 * 1024, signal: controller.signal });
    }
    throw new Error('Source redirect is unavailable.');
  } finally {
    clearTimeout(timer);
  }
}

export function parseJsonp(text) {
  const trimmed = String(text || '').replace(/^\uFEFF/, '').trim().replace(/;\s*$/, '');
  const candidates = [trimmed];
  const firstParen = trimmed.indexOf('(');
  const lastParen = trimmed.lastIndexOf(')');
  if (firstParen >= 0 && lastParen > firstParen) {
    candidates.push(trimmed.slice(firstParen + 1, lastParen).trim());
  }
  const assignment = trimmed.match(/^[\w.$]+\s*=\s*([\s\S]+)$/);
  if (assignment?.[1]) candidates.push(assignment[1].trim());
  const firstBrace = trimmed.indexOf('{');
  const lastBrace = trimmed.lastIndexOf('}');
  if (firstBrace >= 0 && lastBrace > firstBrace) {
    candidates.push(trimmed.slice(firstBrace, lastBrace + 1));
  }
  for (const candidate of candidates) {
    try {
      return JSON.parse(candidate.replace(/;\s*$/, ''));
    } catch (_) {}
  }
  throw new Error('Source returned an invalid JSON/JSONP payload.');
}
