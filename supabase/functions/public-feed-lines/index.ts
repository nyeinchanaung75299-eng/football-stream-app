import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2.49.1";
import { sameSecret, secretAttemptAllowed, noteSecretFailure } from "../_shared/secret_compare.mjs";
import { verifyFeedSyncOidc } from "../_shared/github_oidc.mjs";

// In-isolate cache + soft limit: the scheduled feed sync runs every few
// minutes, so repeat calls must not re-query the database or re-publish
// raw lines at attacker-chosen rates.
let cachedFeed: { at: number; body: string } | null = null;
const feedLimits = new Map<string, { count: number; until: number }>();
function allowFeed(req: Request): boolean {
  // Platform-set identity only (B2-34): x-forwarded-for is spoofable on a
  // direct function call.
  const ip = (req.headers.get("cf-connecting-ip") ||
    req.headers.get("x-real-ip") || "unknown").trim().slice(0, 64);
  const now = Date.now();
  if (feedLimits.size > 4096) {
    for (const [key, value] of feedLimits) if (value.until <= now) feedLimits.delete(key);
    if (feedLimits.size >= 8192 && !feedLimits.has(ip)) return false; // shed, never evict unexpired
  }
  const entry = feedLimits.get(ip);
  if (!entry || entry.until <= now) {
    feedLimits.set(ip, { count: 1, until: now + 60000 });
    return true;
  }
  return ++entry.count <= 30;
}

type MatchRow = {
  id: string;
};

type StreamRow = {
  id: string;
  match_id: string;
  label: string | null;
  resolution: string | null;
  stream_type: string | null;
  stream_url: string | null;
  referer: string | null;
  origin: string | null;
  use_webview: boolean | null;
  is_active: boolean | null;
  priority: number | null;
  available_from: string | null;
  expires_at: string | null;
  health_status: string | null;
  key_id: string | null;
  key_data: string | null;
};

Deno.serve(async (req) => {
  try {
    if (req.method !== "GET" && req.method !== "POST") {
      return json({ error: "Method not allowed." }, 405);
    }

    // Only the scheduled publisher may call this. Primary auth is the
    // workflow's GitHub OIDC token (no shared secret to pair); a paired
    // FEED_SYNC_SECRET remains accepted when configured. Fail closed
    // when neither proof is presented (B3-02).
    const feedSecret = Deno.env.get("FEED_SYNC_SECRET");
    if (!secretAttemptAllowed("public-feed-lines", req)) {
      return json({ error: "Unauthorized." }, 401);
    }
    const oidcOk = await verifyFeedSyncOidc(req.headers.get("x-feed-sync-oidc"));
    const secretOk = !!feedSecret &&
      await sameSecret(req.headers.get("x-feed-sync-secret"), feedSecret);
    if (!oidcOk && !secretOk) {
      noteSecretFailure("public-feed-lines", req);
      return json({ error: "Unauthorized." }, 401);
    }
    if (!allowFeed(req)) return json({ error: "Too many requests." }, 429);
    if (cachedFeed && Date.now() - cachedFeed.at < 60000) {
      return new Response(cachedFeed.body, {
        headers: { "Content-Type": "application/json",
          "Cache-Control": "no-store, max-age=0",
          "Access-Control-Allow-Origin": "*" },
      });
    }

    const supabaseUrl = Deno.env.get("SUPABASE_URL");
    const serviceRole = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");

    if (!supabaseUrl || !serviceRole) {
      return json({ error: "Supabase server credentials are missing." }, 500);
    }

    const admin = createClient(supabaseUrl, serviceRole);

    // Deterministic pagination with explicit truncation flags (B2-34):
    // a partial feed is labelled, never silently published as complete.
    const matches: MatchRow[] = [];
    let matchesTruncated = false;
    for (let offset = 0; ; offset += 500) {
      if (offset >= 2000) {
        // B-38 exact-boundary probe.
        const { data: extra, error: extraError } = await admin
          .from("matches").select("id")
          .eq("is_active", true).eq("is_featured", true)
          .eq("publish_state", "published").is("deleted_at", null)
          .or("is_live.eq.true,and(kickoff_at.gte." +
            new Date(Date.now() - 12 * 3600000).toISOString() + ",kickoff_at.lte." +
            new Date(Date.now() + 7 * 86400000).toISOString() + ")")
          .order("kickoff_at", { ascending: true }).order("id", { ascending: true })
          .range(2000, 2000);
        if (extraError) throw extraError;
        matchesTruncated = (extra ?? []).length > 0;
        break;
      }
      const { data: page, error: pageError } = await admin
        .from("matches").select("id")
        .eq("is_active", true).eq("is_featured", true)
        .eq("publish_state", "published").is("deleted_at", null)
        // B3-27 kickoff window (live rows always stay)
        .or("is_live.eq.true,and(kickoff_at.gte." +
          new Date(Date.now() - 12 * 3600000).toISOString() + ",kickoff_at.lte." +
          new Date(Date.now() + 7 * 86400000).toISOString() + ")")
        .order("kickoff_at", { ascending: true }).order("id", { ascending: true })
        .range(offset, offset + 499);
      if (pageError) throw pageError;
      matches.push(...((page ?? []) as MatchRow[]));
      if ((page ?? []).length < 500) break;
    }
    const matchIds = matches.map((row) => row.id).filter(Boolean);

    if (matchIds.length === 0) {
      const body = JSON.stringify({ ok: true, lines: [], count: 0,
        generated_at: new Date().toISOString(), truncated: false });
      cachedFeed = { at: Date.now(), body };
      return new Response(body, { headers: { "Content-Type": "application/json",
        "Cache-Control": "no-store, max-age=0", "Access-Control-Allow-Origin": "*" } });
    }

    const streams: StreamRow[] = [];
    let streamsTruncated = false;
    // B3-27: chunked IN lists in parallel; order by match then priority
    // so truncation cannot drop every line of some matches.
    const chunks: string[][] = [];
    for (let i = 0; i < matchIds.length; i += 200) chunks.push(matchIds.slice(i, i + 200));
    const settled = await Promise.all(chunks.map(async (chunk) => {
      const rows: StreamRow[] = [];
      for (let offset = 0; ; offset += 1000) {
        if (offset >= 5000) {
          const { data: extra, error: extraError } = await admin
            .from("stream_links").select("id")
            .in("match_id", chunk).eq("is_active", true).eq("use_webview", false)
            .order("match_id", { ascending: true })
            .order("priority", { ascending: true }).order("id", { ascending: true })
            .range(5000, 5000);
          if (extraError) throw extraError;
          if ((extra ?? []).length) streamsTruncated = true;
          break;
        }
        const { data: page, error: pageError } = await admin
          .from("stream_links")
          .select("id,match_id,label,resolution,stream_type,stream_url,referer,origin,use_webview,is_active,priority,available_from,expires_at,health_status,key_id,key_data")
          .in("match_id", chunk).eq("is_active", true).eq("use_webview", false)
          .order("match_id", { ascending: true })
          .order("priority", { ascending: true }).order("id", { ascending: true })
          .range(offset, offset + 999);
        if (pageError) throw pageError;
        rows.push(...((page ?? []) as StreamRow[]));
        if ((page ?? []).length < 1000) break;
      }
      return rows;
    }));
    const now = Date.now();
    // B2-13: validity first, then 20-per-match cap.
    const validStreams = settled.flat().filter((row) => {
        if (!row.stream_url?.trim()) return false;

        const availableFrom = Date.parse(row.available_from ?? "");
        if (Number.isFinite(availableFrom) && now < availableFrom) return false;

        const expiresAt = Date.parse(row.expires_at ?? "");
        if (Number.isFinite(expiresAt) && now >= expiresAt) return false;

        return true;
      });
    const perMatch = new Map<string, number>();
    for (const row of validStreams) {
      const count = perMatch.get(row.match_id) || 0;
      if (count >= 20) { streamsTruncated = true; continue; }
      perMatch.set(row.match_id, count + 1);
      streams.push(row);
    }
    const lines = streams.map((row) => {
        const protectedLine =
          Boolean(row.key_id?.trim()) || Boolean(row.key_data?.trim());

        if (protectedLine) {
          // Preserve the Admin-configured line in the public mirror without
          // exposing the upstream URL or ClearKey values. When the protected
          // API is reachable the Viewer merges the real line by id; when it
          // is not reachable, users can still see that the configured line
          // exists instead of silently losing it from the chooser.
          return {
            id: row.id,
            match_id: row.match_id,
            label: row.label,
            resolution: row.resolution,
            stream_type: normalizeType(row.stream_type, row.stream_url),
            stream_url: "blocked://protected-line",
            referer: null,
            origin: null,
            use_webview: false,
            is_active: true,
            priority: row.priority ?? 100,
            available_from: row.available_from,
            expires_at: row.expires_at,
            health_status: row.health_status ?? "unknown",
            blocked_reason: "protected_api_required",
            viewer_message: "Protected line. Reconnect to load this stream.",
            backup_transport: "github_mirror_protected_metadata",
          };
        }

        return {
          id: row.id,
          match_id: row.match_id,
          label: row.label,
          resolution: row.resolution,
          stream_type: normalizeType(row.stream_type, row.stream_url),
          stream_url: row.stream_url!,
          referer: row.referer,
          origin: row.origin,
          use_webview: false,
          is_active: true,
          priority: row.priority ?? 100,
          available_from: row.available_from,
          expires_at: row.expires_at,
          health_status: row.health_status ?? "unknown",
          backup_transport: "github_mirror_direct",
        };
      });

    const body = JSON.stringify({
      ok: true,
      count: lines.length,
      generated_at: new Date().toISOString(),
      truncated: matchesTruncated || streamsTruncated,
      lines,
    });
    cachedFeed = { at: Date.now(), body };
    return new Response(body, {
      headers: { "Content-Type": "application/json",
        "Cache-Control": "no-store, max-age=0",
        "Access-Control-Allow-Origin": "*" },
    });
  } catch (error) {
    console.error("public-feed-lines failed");
    return json({ ok: false, error: "Public feed is temporarily unavailable." }, 500);
  }
});

function normalizeType(type: string | null, url: string | null) {
  const declared = (type ?? "auto").trim().toLowerCase();
  if (declared === "m3u8") return "hls";
  if (declared === "mpd") return "dash";
  // B-38: type allowlist, never passthrough.
  if (["hls", "dash", "mp4", "flv"].includes(declared)) return declared;

  const lower = (url ?? "").toLowerCase();
  if (lower.includes(".m3u8")) return "hls";
  if (lower.includes(".mpd")) return "dash";
  if (lower.includes(".mp4")) return "mp4";
  if (lower.includes(".flv")) return "flv";
  return "auto";
}

function json(
  body: Record<string, unknown>,
  status = 200,
) {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      "Content-Type": "application/json",
      "Cache-Control": "no-store, max-age=0",
      "Access-Control-Allow-Origin": "*",
    },
  });
}
