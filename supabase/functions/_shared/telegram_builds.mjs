import { readLimitedJson } from "./limited_body.mjs";
import { safeText } from "./telegram_text.mjs";

// T3-26/T3-46: one shared /build implementation for both bots. Each
// tracked workflow is queried by file, so 20 runs of other workflows
// cannot hide it (the old per_page=20 + name filter could). Run URLs
// are only shown when they are really on github.com.
const WORKFLOWS = [
  { file: "deploy-web.yml", label: "Build and Deploy Web Viewer" },
  { file: "publish-viewer-apk.yml", label: "Publish signed Viewer APK" },
  { file: "build-apks.yml", label: "Build Android APKs" },
];
let cache = null, inflight = null;

export async function telegramBuildsText(fetcher = fetch, userAgent = "NCA-Telegram") {
  if (cache && Date.now() - cache.at < 120000) return cache.text;
  if (inflight) return inflight;
  inflight = buildsOnce(fetcher, userAgent).then((value) => {
    // T-30: failures are not cached as success; retry soon instead.
    if (value.ok) cache = { at: Date.now(), text: value.text };
    return value.text;
  }).finally(() => { inflight = null; });
  return inflight;
}

async function buildsOnce(fetcher, userAgent) {
  const results = await Promise.allSettled(WORKFLOWS.map(async (wf) => {
    const response = await fetcher(
      "https://api.github.com/repos/nyeinchanaung75299-eng/football-stream-app" +
        "/actions/workflows/" + wf.file + "/runs?branch=main&per_page=1",
      { headers: { Accept: "application/vnd.github+json", "User-Agent": userAgent },
        signal: AbortSignal.timeout(8000) });
    if (!response.ok) { await response.body?.cancel().catch(() => {}); return null; }
    const json = await readLimitedJson(response, { limit: 1024 * 1024, fallback: null });
    const run = json?.workflow_runs?.[0];
    if (!run) return null;
    let url = "";
    try {
      const parsed = new URL(String(run.html_url || ""));
      if (parsed.protocol === "https:" && parsed.hostname === "github.com")
        url = parsed.href.slice(0, 190);
    } catch (_) { /* omit untrusted URL */ }
    const at = Date.parse(run.updated_at || run.created_at || "");
    return { label: wf.label, status: run.conclusion || run.status || "unknown", url,
      ageMin: Number.isFinite(at) ? Math.max(0, Math.round((Date.now() - at) / 60000)) : null };
  }));
  const recent = results.filter((r) => r.status === "fulfilled" && r.value)
    .map((r) => r.value);
  if (!recent.length)
    return { ok: false, text: "🛠️ Build status temporarily unavailable (GitHub API). Try again shortly." };
  return { ok: true, text: "🛠️ NCA BUILDS\n" + recent.map((r) =>
    safeText(r.label, 55) + ": " + safeText(r.status, 25) +
    (r.ageMin === null ? "" : " (" + r.ageMin + "m ago)") +
    (r.url ? "\n" + r.url : "")).join("\n\n") };
}

