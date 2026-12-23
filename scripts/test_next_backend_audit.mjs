// B2-36 boundary tests for the next-audit backend batch.
import assert from 'node:assert/strict';
import test from 'node:test';
import { allowRate, _resetRateLimits } from
  '../supabase/functions/_shared/rate_limit.mjs';
import { publicSourceUrl } from
  '../supabase/functions/_shared/darkbyte_catalog.mjs';
import { parseFawaCatalog } from
  '../supabase/functions/_shared/fawa_catalog.mjs';

test('B2-14 rejected requests do not block the next window', () => {
  _resetRateLimits();
  const t0 = 1_700_000_000_000;
  for (let i = 0; i < 3; i++)
    assert.equal(allowRate('s', 'id', 3, 60000, t0), true);
  for (let i = 0; i < 50; i++)
    assert.equal(allowRate('s', 'id', 3, 60000, t0), false);
  // Weighted prev-window decays; after it, full allowance again
  // despite the flood (uncapped count would block far longer).
  for (let i = 0; i < 3; i++)
    assert.equal(allowRate('s', 'id', 3, 60000, t0 + 120000), true);
  assert.equal(allowRate('s', 'id', 3, 60000, t0 + 120000), false);
});

test('B2-2 trailing-dot and uppercase private hosts are rejected', () => {
  assert.equal(publicSourceUrl('http://localhost./x.m3u8'), null);
  assert.equal(publicSourceUrl('http://LOCALHOST/x.m3u8'), null);
  assert.equal(publicSourceUrl('http://127.0.0.1./x.m3u8'), null);
  assert.ok(publicSourceUrl('https://cdn.example.com/x.m3u8'));
});

test('B2-29 same name in different leagues/clocks stays separate', () => {
  const card = (name, league, time) =>
    `<a href="/${encodeURIComponent(name)}.html">` +
    `<div class="user-item__name">${name}</div>` +
    `<div class="user-item__playing">${league} ${time}</div></a>`;
  const rows = parseFawaCatalog('Schedule (GMT+1)' +
    card('Arsenal vs Chelsea', 'Premier League', '20:00') +
    card('Arsenal vs Chelsea', 'FA Cup', '22:00') +
    card('Arsenal vs Chelsea --- CH 2', 'Premier League', '20:00'));
  assert.equal(rows.length, 2);
});

test('B-43 cron jobs warn on missing Vault secret, status hides values', async () => {
  const { readFile } = await import('node:fs/promises');
  const sql = await readFile(new URL(
    '../supabase/migrations/20261223020000_backend_partial_cron_visibility.sql',
    import.meta.url), 'utf8');
  // One ordered contract: both missing-secret warnings, the
  // presence-only status function, and its revoke from public roles.
  assert.match(sql, /raise warning '[\s\S]{0,120}?nca_score_sync_cron[\s\S]*raise warning '[\s\S]{0,120}?nca_auto_match_pulse[\s\S]*maintenance_cron_status\(\)[\s\S]*vault_secret_seeded boolean[\s\S]*revoke all on function nca_private\.maintenance_cron_status\(\)\s*\n?\s*from public, anon, authenticated/);
  assert.doesNotMatch(sql, /select[^;]*decrypted_secret[^;]*maintenance/);
});
