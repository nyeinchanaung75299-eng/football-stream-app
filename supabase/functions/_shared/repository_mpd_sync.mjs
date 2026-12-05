import {repositoryLineIdentity} from './repository_matches.mjs';

const timeZone = new Intl.DateTimeFormat('en-CA', {timeZone:'Asia/Yangon'});
const generic = new Set(['football', 'soccer', 'live sports', 'live events']);
const key = value => String(value ?? '').trim().toLowerCase().replace(/\s+/g, ' ');
const badge = url => /^https:\/\/img\.sofascore\.com\/api\/v1\/team\/(\d+)\/image(?:\?.*)?$/.exec(url ?? '')?.[1];

function teamClass(name) {
 const text = key(name).normalize('NFKC');
 return [
  text.match(/\bu[\s-]?(\d{1,2})\b/)?.[1] ?? '',
  /\b(?:women(?:'s)?|ladies|female|frauen|femenino|femenina|femminile)\b/.test(text),
  /(?:\b(?:reserves?|reserve team)|\s(?:ii|b))\s*$/.test(text),
 ];
}

function fixtureGroup(entry) {
 const meta = entry.event_meta ?? {};
 const home = badge(meta.home_logo_url);
 const away = badge(meta.away_logo_url);
 if (!home || !away || home === away) return null;
 const instant = Date.parse(meta.kickoff_at ?? '');
 const day = Number.isFinite(instant) ? timeZone.format(instant) : meta.source_civil_date;
 if (typeof day !== 'string' || !/^\d{4}-\d{2}-\d{2}$/.test(day)) return null;
 return JSON.stringify([day, home, away, teamClass(meta.home_team), teamClass(meta.away_team)]);
}

function eligibleMpd(line) {
 if (line.stream_type !== 'dash' || typeof line.id !== 'string' || !line.id ||
     !/^https?:\/\/[^\s]+$/i.test(line.stream_url ?? '') ||
     line.configuration_status === 'requires_drm' || line.license_url ||
     !['', 'none', 'clearkey'].includes(line.drm_type ?? '')) return false;
 const kid = line.key_id ?? '';
 const data = line.key_data ?? '';
 if (!kid && !data) return line.drm_type !== 'clearkey';
 return /^[a-f0-9]{32}$/i.test(kid) && /^[a-f0-9]{32}$/i.test(data);
}

// Existing imports are the authority for the destination match. A source
// time without a zone contributes its date but never changes the kickoff.
export function planRepositoryMpdSync(entries, previous) {
 const byId = new Map(entries.map(row => [row.id, row]));
 const groups = new Map();
 const namedLeagues = new Map();
 for (const entry of entries) {
  const group = fixtureGroup(entry);
  const league = key(entry.event_meta?.league);
  if (!group || !league || generic.has(league)) continue;
  const leagues = namedLeagues.get(group) ?? new Set();
  leagues.add(league);
  namedLeagues.set(group, leagues);
 }
 const importsByEntry = new Map();
 for (const row of previous) {
  const entry = byId.get(row.id);
  if (!entry) continue;
  const group = fixtureGroup(entry);
  const relation = row.repository_match_imports;
  const links = Array.isArray(relation) ? relation : relation ? [relation] : [];
  importsByEntry.set(row.id, links.map(link => link.match_id));
  if (!group || !links.length) continue;
  const targets = groups.get(group) ?? new Map();
  for (const link of links) targets.set(link.match_id, {entry, match:link.matches});
  groups.set(group, targets);
 }
 const plans = new Map();
 for (const entry of entries) {
  if (importsByEntry.get(entry.id)?.length) continue;
  const group = fixtureGroup(entry);
  const targets = groups.get(group);
  if (targets?.size !== 1) continue;
  const [matchId, target] = targets.entries().next().value;
  const match = target.match;
  const confirmed = Date.parse(target.entry.event_meta.kickoff_at ?? '');
  const league = key(target.entry.event_meta.league);
  const sourceLeague = key(entry.event_meta.league);
  if (!match?.is_active || match.deleted_at || match.is_finished ||
      match.publish_state !== 'published' ||
      !Number.isFinite(confirmed) || Date.parse(match.kickoff_at ?? '') !== confirmed ||
      !league || generic.has(league) ||
      (sourceLeague !== league && (!generic.has(sourceLeague) || namedLeagues.get(group)?.size !== 1))) continue;
  const lines = plans.get(matchId) ?? [];
  for (const line of entry.streams ?? []) {
   if (eligibleMpd(line)) lines.push({entryId:entry.id, line});
  }
  if (lines.length) plans.set(matchId, lines);
 }
 return plans;
}

export async function syncRepositoryMpds(client, entries, previous, check) {
 const plans = planRepositoryMpdSync(entries, previous);
 let added = 0;
 let failed = 0;
 for (const [matchId, candidates] of plans) {
  try {
   const saved = await check(client.from('stream_links')
    .select('stream_type,stream_url,key_id,key_data,use_webview,channel_lines(stream_type,stream_url,key_id,key_data)')
    .eq('match_id', matchId));
   const seen = new Set(saved.filter(row => !row.use_webview)
    .map(row => row.channel_lines ?? row).filter(row => row.stream_type === 'dash')
    .map(repositoryLineIdentity));
   for (const {entryId, line} of candidates) {
    const identity = repositoryLineIdentity(line);
    if (seen.has(identity)) continue;
    try {
     const result = await check(client.rpc('add_connected_source_line_to_match', {
      p_entry_id:entryId, p_source_line_id:line.id, p_match_id:matchId,
     }));
     seen.add(identity);
     if (result && result.already_exists === false) added++;
    } catch {
     failed++;
    }
   }
  } catch {
   failed++;
  }
 }
 return {mpd_lines_added:added, ...(failed ? {mpd_sync_failures:failed} : {})};
}
