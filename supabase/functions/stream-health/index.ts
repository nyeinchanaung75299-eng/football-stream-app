import { verifyAdminSession } from "../_shared/admin_session.mjs";
import "jsr:@supabase/functions-js/edge-runtime.d.ts";

// Provided by the Supabase Edge Runtime; not in the JSR type package.
declare const EdgeRuntime: { waitUntil(promise: Promise<unknown>): void };
import { createClient, type SupabaseClient } from "jsr:@supabase/supabase-js@2.49.1";
import { probeStreamFirstChunk } from "../_shared/stream_probe.mjs";
import { probeChannelMedia } from "../_shared/channel_media_probe.mjs";
import { readLimitedJson } from "../_shared/limited_body.mjs";
import { sameSecret, sameSecretDigest, secretAttemptAllowed, noteSecretFailure } from "../_shared/secret_compare.mjs";
import { allowRate } from "../_shared/rate_limit.mjs";

type LinkRow = {
  id: string;
  match_id: string;
  stream_url: string | null;
  referer: string | null;
  origin: string | null;
  use_webview: boolean | null;
  webview_url: string | null;
};

type ChannelLineRow = {
  id: string;
  channel_id: string;
  stream_url: string | null;
  referer: string | null;
  origin: string | null;
  stream_type?: string;
  key_id?: string | null;
  key_data?: string | null;
};

Deno.serve(async (req) => {
  try {
    if (req.method !== "POST") {
      return json({ error: "Method not allowed." }, 405);
    }

    const supabaseUrl = Deno.env.get("SUPABASE_URL");
    const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
    const serviceRole = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
    // Per-function secret preferred; shared CRON_SECRET is the fallback
    // during rotation (Backend-13).
    const cronSecret = Deno.env.get("STREAM_HEALTH_CRON_SECRET") || Deno.env.get("CRON_SECRET");

    if (!supabaseUrl || !serviceRole) {
      return json({ error: "Supabase server credentials are missing." }, 500);
    }

    let cronAuthorized = false;
    if (cronSecret && req.headers.has("x-cron-secret")) {
      if (!secretAttemptAllowed("stream-health-cron", req)) {
        return json({ error: "Too many attempts." }, 429);
      }
      cronAuthorized = await sameSecret(req.headers.get("x-cron-secret"), cronSecret);
      if (!cronAuthorized) noteSecretFailure("stream-health-cron", req);
    }

    const admin = createClient(supabaseUrl, serviceRole);
    const pulse = req.headers.get('x-nca-channel-source-key');
    let healthWorker = false;
    if (pulse && /^[a-f\d]{64}$/i.test(pulse)) {
      if (!secretAttemptAllowed("stream-health-pulse", req)) return json({error:"Too many attempts."},429);
      const {data: auth} = await admin.from('channel_source_sync_auth').select('secret_sha256').eq('id',1).maybeSingle();
      healthWorker = await sameSecretDigest(pulse, auth?.secret_sha256 || "");
      if (!healthWorker) noteSecretFailure("stream-health-pulse", req);
      cronAuthorized ||= healthWorker;
    }
    let adminAuthorized = false;
    let adminActor = "admin";

    if (!cronAuthorized && anonKey) {
      const authHeader = req.headers.get("Authorization") ?? "";
      if (authHeader.startsWith("Bearer ")) {
        const verified = await verifyAdminSession({
          authorization: authHeader, base: supabaseUrl, key: anonKey,
        });
        adminAuthorized = verified.ok;
        if (verified.actorId) adminActor = verified.actorId;
      }
    }

    if (!cronAuthorized && !adminAuthorized) {
      return json({ error: "Admin or cron access required." }, 401);
    }

    let body;
    try { body = await readLimitedJson(req, { limit: 16384, strict: true, allowEmpty: true, fallback: {} }); }
    catch (error: any) { return json({ error: "Invalid health request." }, error?.status || 400); }
    // B-23: direct admin calls rate-limited per actor; all=true tighter.
    if (adminAuthorized && !cronAuthorized &&
        !allowRate("stream-health-admin", adminActor, body?.all === true ? 4 : 20)) {
      return json({ error: "Too many health requests. Try again shortly." }, 429);
    }
    const linkId = body?.link_id?.toString();
    const matchId = body?.match_id?.toString();
    const channelLineId = body?.channel_line_id?.toString();
    const channelId = body?.channel_id?.toString();
    const checkAll = body?.all === true || cronAuthorized;

    const rpc = async (name: string, fields: Record<string,unknown> = {}) => {
      const {data,error} = await admin.rpc(name,fields);
      if(error){
        // Keep the Postgres code/message for server logs (the 2026-12-21
        // start_job 500 was undiagnosable from "stream-health failed"
        // alone); the client response stays generic.
        const failure = new Error('Health operation failed: ' + name);
        (failure as any).code = error.code || null;
        (failure as any).detail = String(error.message || '').slice(0, 200);
        throw failure;
      }
      return data;
    };
    const action = String(body.action || '');
    if (healthWorker && action !== 'work') return json({error:'Worker access only'},403);
    if (action === 'work') {
      if (!cronAuthorized) return json({error:'Worker authorization required'},403);
      // B2-17: one global work chain at a time (DB lease cap).
      const workOwner = crypto.randomUUID();
      const workClaim = await admin.rpc('claim_maintenance_lease',
        {p_name:'stream-health-work',p_owner:workOwner,p_ttl_seconds:120});
      if (workClaim.error || workClaim.data !== true)
        return json({ok:true,skipped:true,reason:'work_already_running'});
      const releaseWork = async () => {
        await admin.rpc('release_maintenance_lease',
          {p_name:'stream-health-work',p_owner:workOwner}).then(()=>{},()=>{});
      };
      try {
      const items = await rpc('claim_channel_health_items',{p_limit:24}) || [];
      // Per-item isolation: one probe/finish failure must not abandon
      // the rest of the claimed batch (they would sit in 'checking'
      // until lease expiry) or kill the self-invocation chain. A
      // failed finish leaves the item leased; the claim RPC caps
      // attempts so a poison item cannot loop forever.
      let cursor=0, processed=0, failedItems=0;
      await Promise.all(Array.from({length:6},async()=>{while(cursor<items.length){
        const item=items[cursor++];
        try {
          let result;
          try {
            result=item.configuration ? await probeChannelMedia(item.configuration) : {
              health_status:'unknown',http_status:0,latency_ms:0,manifest_status:'not_tested',segment_status:'not_tested',drm_status:'unknown',detail:'Line removed',
            };
          } catch {
            result={health_status:'unknown',http_status:0,latency_ms:0,
              manifest_status:'unavailable',segment_status:'not_tested',
              drm_status:'unknown',detail:'Media check error'};
          }
          // B2-3: fencing token = claim attempts.
          const finish = await admin.rpc('finish_channel_health_item',
            {p_item:item.item_id,p_hash:item.config_hash,p_result:result,
             p_attempts:item.attempts ?? null});
          if (finish.error && ['PGRST202','42883'].includes(finish.error.code || '')) {
            await rpc('finish_channel_health_item',{p_item:item.item_id,p_hash:item.config_hash,p_result:result});
          } else if (finish.error) {
            const failure = new Error('Health operation failed: finish');
            (failure as any).code = finish.error.code || null;
            throw failure;
          }
          processed++;
        } catch (itemError) {
          failedItems++;
          console.error(JSON.stringify({event:'channel_health_item_failed',
            item_id:item.item_id ?? null,
            code:(itemError as any)?.code || null}));
        }
      }}));
      const job=await rpc('channel_health_job_status');
      // B2-29: self-invocation chain is budgeted by count and deadline so
      // a claim/finish failure cannot create an unbounded cost chain. The
      // scheduled worker re-kicks a still-running job after the budget.
      // B3-30: server-derived chain budget; caller values only shrink it.
      const chain=Math.max(0,Math.min(40,Number(body.chain)||0));
      const deadline=Number(body.deadline)||0;
      const chainDeadline=deadline>Date.now()&&deadline<Date.now()+10*60000
        ?deadline:Date.now()+10*60000;
      await releaseWork();
      if(items.length && job.status==='running' && chain<40 && Date.now()<chainDeadline){
        const next=fetch(supabaseUrl+'/functions/v1/stream-health',{method:'POST',
          headers:{'Content-Type':'application/json',...(pulse?{'x-nca-channel-source-key':pulse}:{'x-cron-secret':cronSecret||''})},
          body:JSON.stringify({action:'work',chain:chain+1,deadline:chainDeadline}),
          signal:AbortSignal.timeout(55000),
        }).then(response=>response.body?.cancel()).catch(()=>{});
        EdgeRuntime.waitUntil(next);
      }
      return json({ok:true,processed,failed:failedItems,claimed:items.length,job});
      } finally { await releaseWork(); }
    }
    if (action) {
      if(!adminAuthorized)return json({error:'Admin access required'},403);
      if(action==='start_job'){
        await rpc('start_channel_health_job',{p_mode:String(body.mode||'all')});
        return json({ok:true,job:await rpc('channel_health_job_status')});
      }
      if(action==='job_status')return json({ok:true,job:await rpc('channel_health_job_status')});
      if(['pause_job','resume_job','cancel_job'].includes(action)){
        if(!/^[a-f\d-]{36}$/i.test(String(body.job_id||'')))return json({error:'Invalid job id'},400);
        const status=action==='pause_job'?'paused':action==='resume_job'?'running':'cancelled';
        const {data:changed,error}=await admin.from('channel_health_jobs').update({status,updated_at:new Date().toISOString()})
          .eq('id',String(body.job_id)).in('status',['running','paused']).select('id');
        if(error)throw new Error('Could not change scan state');
        if(!changed?.length)return json({error:'Job not found or already finished'},404); // B3-30 no false success
        if(status==='running'){
          // The job is already durably running; a failed kick is picked
          // up by the 2-minute recovery cron and must not 500 the Admin.
          try { await rpc('request_channel_health_worker'); }
          catch (kickError) {
            console.error(JSON.stringify({event:'channel_health_kick_failed',
              code:(kickError as any)?.code || null}));
          }
        }
        return json({ok:true,job:await rpc('channel_health_job_status')});
      }
      if(action==='preview' || action==='record_playback'){
        const id=String(body.channel_line_id||'');
        if(!/^[a-f\d-]{36}$/i.test(id))return json({error:'Invalid channel line'},400);
        const {data:line,error}=await admin.from('channel_lines').select('id,label,stream_type,key_id,key_data').eq('id',id).single();
        if(error||!line)return json({error:'Channel line unavailable'},404);
        const version=await rpc('channel_line_config_hash',{p_id:id});
        // Masked preview only (Backend-31): Admin playback test loads the
        // protected line through the public streams route; raw URL/keys
        // never leave this function.
        if(action==='preview')return json({ok:true,line:{
          id:line.id,label:line.label,stream_type:line.stream_type,
          has_clearkey:Boolean(line.key_id&&line.key_data),
        },version});
        if(body.version!==version)return json({error:'Source changed; test the current line'},409);
        const status=String(body.status);
        if(!['verified','failed','unsupported'].includes(status))return json({error:'Invalid playback result'},400);
        if(status==='verified' && !(Number(body.frames)>=10 && Number(body.frames)<=100000 &&
            Number(body.width)>=16 && Number(body.width)<=7680 && Number(body.height)>=16 &&
            Number(body.height)<=4320 && Number(body.advanced)>0.2 && Number(body.advanced)<=86400))
          return json({error:'Decoded video frames required'},400);
        // B-23: atomic check+write RPC; pre-migration fallback.
        const recorded=await admin.rpc('record_channel_playback',
          {p_id:id,p_version:version,p_status:status,
           p_device:String(body.device||'Admin').slice(0,30)});
        if(!recorded.error){
          if(recorded.data!==true)
            return json({error:'Source changed; test the current line'},409);
          return json({ok:true});
        }
        if(!['PGRST202','42883'].includes(recorded.error.code||''))
          throw new Error('Could not store playback result');
        const {error:updateError}=await admin.from('channel_lines').update({playback_status:status,playback_device:String(body.device||'Admin').slice(0,30),last_playback_checked_at:new Date().toISOString()}).eq('id',id);
        if(updateError)throw new Error('Could not store playback result');
        return json({ok:true});
      }
      return json({error:'Unknown health action'},400);
    }

    // Channel-line checks are explicitly scoped to one private channel or
    // line. They never return a stream URL, referer, key, or playback token.
    if (channelLineId || channelId) {
      let channelQuery = admin
        .from("channel_lines")
        .select("id,channel_id,stream_url,stream_type,referer,origin,key_id,key_data")
        .eq("is_active", true)
        .order("sort_order", { ascending: true })
        .limit(channelLineId ? 1 : 30);

      if (channelLineId) {
        channelQuery = channelQuery.eq("id", channelLineId);
      } else if (channelId) {
        channelQuery = channelQuery.eq("channel_id", channelId);
      }

      const { data, error } = await channelQuery;
      if (error) throw error;
      const lines = (data ?? []) as ChannelLineRow[];
      const results = await mapPool(lines, 6,
        (line) => checkChannelLine(admin, line));

      if (channelLineId && results.length === 1) {
        return json({ ok: true, ...results[0] });
      }
      return json({
        ok: true,
        checked: results.length,
        summary: healthSummary(results),
        results,
      });
    }

    let query = admin
      .from("stream_links")
      .select(
        "id,match_id,stream_url,referer,origin,use_webview,webview_url",
      )
      .eq("is_active", true)
      .order("last_checked_at", { ascending: true, nullsFirst: true }) // B3-30 rotation
      .order("priority", { ascending: true })
      .limit(checkAll ? 100 : 30);

    if (linkId) {
      query = query.eq("id", linkId);
    } else if (matchId) {
      query = query.eq("match_id", matchId);
    } else if (!checkAll) {
      return json(
        { error: "link_id, match_id, or all=true is required." },
        400,
      );
    }

    const { data, error } = await query;
    if (error) throw error;

    const links = (data ?? []) as LinkRow[];

    const results = await mapPool(links, 6,
      (link) => checkLink(admin, link));

    if (linkId && results.length === 1) {
      return json({ ok: true, ...results[0] });
    }

    return json({
      ok: true,
      checked: results.length,
      summary: healthSummary(results),
      results,
    });
  } catch (error) {
    console.error(JSON.stringify({event:'stream-health failed',
      code:(error as any)?.code || null,
      detail:String((error as any)?.detail || (error as any)?.message || '')
        .slice(0, 200)}));
    return json({ ok: false, error: "Stream health check failed.",
      code: (error as any)?.code || 'health_failed' }, 500);
  }
});

async function checkLink(
  admin: SupabaseClient,
  link: LinkRow,
) {
  const url = link.use_webview ? link.webview_url : link.stream_url;

  let health = "failed";
  let statusCode = 0;
  let latency = 0;
  let detail = "";

  if (!url) {
    detail = "URL is empty.";
  } else {
    const headers: Record<string, string> = {
      "Accept": "*/*",
      "Range": "bytes=0-4095",
      "User-Agent": "FootballStreamHealth/1.0",
    };

    if (link.referer) headers["Referer"] = link.referer;
    if (link.origin) headers["Origin"] = link.origin;

    const result = await probeStreamFirstChunk(url, { headers,
      // A WebView page is HTML by design; media lines get the
      // probe's HTML-page guard.
      validateFirstChunk: link.use_webview ? () => true : null });
    health = result.status;
    statusCode = result.httpStatus;
    latency = result.latencyMs;
    detail = result.detail;
  }

  const checkedAt = new Date().toISOString();

  const { error: saveError } = await admin
    .from("stream_links")
    .update({
      health_status: health,
      health_latency_ms: latency,
      last_checked_at: checkedAt,
    })
    .eq("id", link.id);
  if (saveError) {
    console.error(JSON.stringify({event:'stream_health_save_failed',
      code:saveError.code || null}));
  }

  return {
    id: link.id,
    match_id: link.match_id,
    health_status: health,
    latency_ms: latency,
    http_status: statusCode,
    checked_at: checkedAt,
    detail,
    persisted: !saveError,
  };
}

async function checkChannelLine(
  admin: SupabaseClient,
  line: ChannelLineRow,
) {
  const before = await admin.rpc('channel_line_config_hash',{p_id:line.id});
  const media = await probeChannelMedia(line);
  const result = {health:media.health_status,latency:media.latency_ms,statusCode:media.http_status};
  const checkedAt = new Date().toISOString();
  const after = await admin.rpc('channel_line_config_hash',{p_id:line.id});
  if(before.error || after.error || before.data!==after.data)return {id:line.id,channel_id:line.channel_id,health_status:'unknown',detail:'Source changed during check'};

  const { error: saveError } = await admin
    .from("channel_lines")
    .update({
      health_status: result.health,
      health_latency_ms: result.latency,
      health_http_status: result.statusCode,
      last_checked_at: checkedAt,
      manifest_status:media.manifest_status,segment_status:media.segment_status,drm_status:media.drm_status,health_detail:media.detail,
    })
    .eq("id", line.id);

  return {
    id: line.id,
    channel_id: line.channel_id,
    health_status: result.health,
    latency_ms: result.latency,
    http_status: result.statusCode,
    checked_at: checkedAt,
    manifest_status:media.manifest_status,segment_status:media.segment_status,drm_status:media.drm_status,
    persisted: !saveError,
  };
}

// Bounded worker pool: a slow line occupies one slot instead of
// stalling a whole sequential wave; result order is preserved.
async function mapPool<T, R>(
  items: T[], concurrency: number, work: (item: T) => Promise<R>,
): Promise<R[]> {
  const results = new Array<R>(items.length);
  let cursor = 0;
  await Promise.all(Array.from(
    { length: Math.min(concurrency, items.length) },
    async () => {
      while (cursor < items.length) {
        const index = cursor++;
        results[index] = await work(items[index]);
      }
    }));
  return results;
}

function healthSummary(results: Record<string, unknown>[]) {
  return {
    healthy: results.filter((x) => x.health_status === "healthy").length,
    slow: results.filter((x) => x.health_status === "slow").length,
    failed: results.filter((x) => x.health_status === "failed").length,
    unknown: results.filter((x) => x.health_status === "unknown").length,
  };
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
