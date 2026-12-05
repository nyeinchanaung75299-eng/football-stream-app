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

// A single dated entry in a named competition anchors the Live 2 card.
// Offset-free times contribute a source date without setting the kickoff.
export function collectLive2Mpds(entries) {
 const groups = new Map();
 for (const entry of entries) {
  const group = fixtureGroup(entry);
  if (!group) continue;
  const peers = groups.get(group) ?? [];
  peers.push(entry);
  groups.set(group, peers);
 }
 const updated = new Map();
 for (const peers of groups.values()) {
  const named = peers.filter(entry => {
   const league = key(entry.event_meta.league);
   return league && !generic.has(league);
  });
  const leagues = new Set(named.map(entry => key(entry.event_meta.league)));
  const timed = named.filter(entry => Number.isFinite(Date.parse(entry.event_meta.kickoff_at ?? '')));
  if (leagues.size !== 1 || timed.length !== 1) continue;
  const anchor = timed[0];
  const streams = [...(anchor.streams ?? [])];
  const seen = new Set(streams.filter(line => line.stream_type === 'dash').map(repositoryLineIdentity));
  for (const peer of peers) {
   if (peer === anchor) continue;
   const league = key(peer.event_meta.league);
   if (league !== key(anchor.event_meta.league) && !generic.has(league)) continue;
   for (const line of peer.streams ?? []) {
    if (!eligibleMpd(line)) continue;
    const identity = repositoryLineIdentity(line);
    if (seen.has(identity)) continue;
    streams.push(line);
    seen.add(identity);
   }
  }
  if (streams.length > (anchor.streams?.length ?? 0)) updated.set(anchor.id, {...anchor, streams});
 }
 return entries.map(entry => updated.get(entry.id) ?? entry);
}
