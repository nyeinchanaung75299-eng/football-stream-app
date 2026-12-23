import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2.49.1";
import { probeStreamFirstChunk } from "../_shared/stream_probe.mjs";
import { readLimitedJson } from "../_shared/limited_body.mjs";
import { verifyAdminSession } from "../_shared/admin_session.mjs";
import { sameSecret, secretAttemptAllowed, noteSecretFailure } from "../_shared/secret_compare.mjs";

let maintenanceRunning = false;

Deno.serve(async (req) => {
  try {
    if (req.method !== "POST") {
      return json({ error: "Method not allowed." }, 405);
    }

    const supabaseUrl = Deno.env.get("SUPABASE_URL");
    const serviceRole = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
    const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
    const cronSecret = Deno.env.get("SCORE_SYNC_CRON_SECRET") || Deno.env.get("CRON_SECRET");

    if (!supabaseUrl || !serviceRole) {
      return json({ error: "Supabase server credentials are missing." }, 500);
    }

    const authHeader = req.headers.get("Authorization") ?? "";
    let cronAuthorized = false;
    if (cronSecret && req.headers.has("x-cron-secret")) {
      if (!secretAttemptAllowed("score-sync-cron", req)) {
        return json({ error: "Too many attempts." }, 429);
      }
      cronAuthorized = await sameSecret(req.headers.get("x-cron-secret"), cronSecret);
      if (!cronAuthorized) noteSecretFailure("score-sync-cron", req);
    }

    let adminAuthorized = false;
    if (!cronAuthorized && anonKey && authHeader.startsWith("Bearer ")) {
      const verified = await verifyAdminSession({
        authorization: authHeader, base: supabaseUrl, key: anonKey,
      });
      adminAuthorized = verified.ok;
    }

    if (!cronAuthorized && !adminAuthorized) {
      return json({ error: "Unauthorized" }, 401);
    }

    let body;
    try { body = await readLimitedJson(req, { limit: 16384, strict: true, allowEmpty: true, fallback: {} }); }
    catch (error: any) { return json({ error: "Invalid maintenance request." }, error?.status || 400); }
    const force = adminAuthorized && body?.force === true;

    if (maintenanceRunning) {
      return json({ ok: false, skipped: "already_running" }, 409);
    }
    maintenanceRunning = true;
    const client = createClient(supabaseUrl, serviceRole);
    // Cross-isolate overlap guard (Backend-30): claim the DB maintenance
    // lease so concurrent Edge isolates cannot run maintenance twice.
    // Pre-migration (RPC missing) this falls back to the per-isolate flag
    // above; an expired lease is taken over by the RPC itself.
    const leaseOwner = crypto.randomUUID();
    let leaseClaimed = false;
    try {
      const { data: claimed, error: leaseError } = await client.rpc(
        "claim_maintenance_lease",
        { p_name: "football-score-sync", p_owner: leaseOwner, p_ttl_seconds: 240 },
      );
      if (leaseError || claimed !== true) { // B3-29 fail closed
        maintenanceRunning = false;
        return json({ ok: false, skipped: "already_running" }, 409);
      }
      leaseClaimed = true;
    } catch (_) {
      maintenanceRunning = false;
      return json({ ok: false, skipped: "lease_unavailable" }, 409);
    }
    try {
    const now = new Date();

    // These use different tables and can run concurrently. Wait for expired
    // links to be disabled before probing active streams.
    const [staleCleanup, expiredStreamCleanup] = await Promise.all([
      hideStaleMatches(client, now),
      disableExpiredStreams(client, now),
    ]);
    const healthSummary = await syncStreamHealth(client, now, force);

    // Partial failures are reported, never disguised as success
    // (Backend-30): cron monitoring can alert on ok:false / partial:true.
    const failures = [staleCleanup, expiredStreamCleanup, healthSummary]
      .filter((part: any) => part?.error).length;
    return json({
      ok: failures === 0,
      partial: failures > 0 && failures < 3,
      maintenance_only: true,
      stale_cleanup: staleCleanup,
      expired_stream_cleanup: expiredStreamCleanup,
      stream_health: healthSummary,
      forced: force,
      checked_at: now.toISOString(),
    }, failures === 3 ? 502 : 200);
    } finally {
      maintenanceRunning = false;
      if (leaseClaimed) {
        try {
          await client.rpc("release_maintenance_lease", {
            p_name: "football-score-sync", p_owner: leaseOwner,
          });
        } catch (_) {
          // Lease expires on its own; a failed release must not mask the
          // maintenance result.
        }
      }
    }
  } catch (error) {
    console.error("football maintenance failed");
    return json({ error: "Football maintenance failed." }, 500);
  }
});

async function hideStaleMatches(client: any, now: Date) {
  const cutoff = new Date(now.getTime() - 5 * 60 * 60 * 1000).toISOString();
  const { data: rows, error } = await client
    .from("matches")
    .select("id")
    .eq("is_active", true)
    .eq("publish_state", "published")
    .eq("is_featured", true)
    .eq("is_live", false)
    .lt("kickoff_at", cutoff)
    .order("kickoff_at", { ascending: true })
    .limit(500);

  if (error) {
    console.error("Stale-match cleanup query failed");
    return { hidden: 0, grace_hours: 5, error: true };
  }

  const ids = (rows ?? []).map((row: any) => row.id).filter(Boolean);
  if (ids.length === 0) {
    return { hidden: 0, grace_hours: 5 };
  }

  const { error: updateError } = await client
    .from("matches")
    .update({
      is_featured: false,
      is_live: false,
    })
    .in("id", ids)
    .eq("is_active", true).eq("publish_state", "published")
    .eq("is_featured", true).eq("is_live", false)
    .lt("kickoff_at", cutoff); // B2-18 predicate re-check

  if (updateError) {
    console.error("Stale-match cleanup update failed");
    return { hidden: 0, grace_hours: 5, error: true };
  }

  return { hidden: ids.length, grace_hours: 5 };
}

async function disableExpiredStreams(client: any, now: Date) {
  // B3-29: bounded batch (500/run); next cron continues.
  const { data: expired, error: selectError } = await client
    .from("stream_links").select("id")
    .eq("is_active", true).not("expires_at", "is", null)
    .lt("expires_at", now.toISOString()).order("expires_at").limit(500);
  if (selectError) return { disabled: 0, error: true };
  const ids = (expired ?? []).map((row: any) => row.id);
  if (!ids.length) return { disabled: 0 };
  const { data: rows, error } = await client
    .from("stream_links")
    .update({ is_active: false, health_status: "failed" })
    .in("id", ids).eq("is_active", true)
    .lt("expires_at", now.toISOString()).select("id"); // B2-18

  if (error) {
    console.error("Expired-stream cleanup failed");
    return { disabled: 0, error: true };
  }

  return { disabled: (rows ?? []).length };
}

async function syncStreamHealth(
  client: any,
  now: Date,
  force: boolean,
) {
  // Ordered window that rotates across the whole catalogue (B2-29):
  // window count derives from the actual match count, so matches beyond
  // the first 1000 are eventually health-checked instead of starved.
  const { count: matchCount } = await client
    .from("matches").select("id", { count: "exact", head: true })
    .eq("is_active", true).eq("publish_state", "published").eq("is_featured", true);
  const windows = Math.max(1, Math.ceil((matchCount || 0) / 200));
  const windowOffset = (Math.floor(now.getTime() / 60000) % windows) * 200; // B3-29 rotates every minute, not tied to 5-min cron
  const { data: matches, error: matchError } = await client
    .from("matches")
    .select("id")
    .eq("is_active", true)
    .eq("publish_state", "published")
    .eq("is_featured", true)
    .order("kickoff_at", { ascending: true })
    .order("id", { ascending: true })
    .range(windowOffset, windowOffset + 199);

  if (matchError) {
    console.error("Health match query failed");
    return { checked: 0, healthy: 0, slow: 0, failed: 0, unknown: 0, error: true };
  }

  const matchIds = (matches ?? [])
    .map((row: any) => row.id)
    .filter(Boolean);

  if (matchIds.length === 0) {
    return { checked: 0, healthy: 0, slow: 0, failed: 0, unknown: 0 };
  }

  // Reduce repeat external stream probes on routine cron invocations.
  // Admin "force" still bypasses the age guard for manual diagnostics.
  const minAgeMs = 15 * 60 * 1000;
  const dueBefore = new Date(now.getTime() - minAgeMs).toISOString();

  let linkQuery = client
    .from("stream_links")
    .select(
      "id,match_id,stream_url,referer,origin,use_webview,webview_url,last_checked_at",
    )
    .eq("is_active", true)
    .in("match_id", matchIds)
    .order("last_checked_at", { ascending: true, nullsFirst: true })
    .limit(force ? 48 : 24); // B3-29 oldest-checked first, larger rotating batch

  if (!force) {
    linkQuery = linkQuery.or(
      "last_checked_at.is.null,last_checked_at.lt." + dueBefore,
    );
  }

  const { data: links, error: linkError } = await linkQuery;

  if (linkError) {
    console.error("Health link query failed");
    return { checked: 0, healthy: 0, slow: 0, failed: 0, unknown: 0, error: true };
  }

  const due = links ?? [];

  const totals = {
    checked: 0,
    healthy: 0,
    slow: 0,
    failed: 0,
    unknown: 0,
  };

  for (let offset = 0; offset < due.length; offset += 4) {
    const batch = due.slice(offset, offset + 4);
    const results = await Promise.all(
      batch.map((link: any) => probeStreamLink(client, link)),
    );

    for (const status of results) {
      totals.checked += 1;
      if (status === "healthy") totals.healthy += 1;
      else if (status === "slow") totals.slow += 1;
      else if (status === "failed") totals.failed += 1;
      else totals.unknown += 1;
    }
  }

  return totals;
}

async function probeStreamLink(
  client: any,
  link: any,
): Promise<"healthy" | "slow" | "failed" | "unknown"> {
  const url = link.use_webview ? link.webview_url : link.stream_url;

  if (!url) {
    await updateHealth(client, link, "failed", 0);
    return "failed";
  }

  const headers: Record<string, string> = {
    "Accept": "*/*",
    "Range": "bytes=0-4095",
  };
  if (link.referer) headers["Referer"] = link.referer;
  if (link.origin) headers["Origin"] = link.origin;

  const result = await probeStreamFirstChunk(url, {
    headers, timeoutMs: 6500, slowMs: 2800,
    validateFirstChunk: link.use_webview ? () => true : null,
  });
  const status = result.status;
  const latency = result.latencyMs;

  await updateHealth(client, link, status, latency);
  return status;
}

async function updateHealth(
  client: any,
  link: any,
  status: string,
  latency: number,
) {
  let query = client
    .from("stream_links")
    .update({
      health_status: status,
      health_latency_ms: latency,
      last_checked_at: new Date().toISOString(),
    })
    .eq("id", link.id).eq("is_active", true);
  query = link.use_webview
    ? query.eq("webview_url", link.webview_url)
    : query.eq("stream_url", link.stream_url); // B2-18 config still current
  const { error } = await query;

  if (error) {
    console.error("Health update failed");
  }
}

function json(data: unknown, status = 200) {
  return new Response(JSON.stringify(data), {
    status,
    headers: {
      "Content-Type": "application/json",
      "Cache-Control": "no-store",
    },
  });
}
