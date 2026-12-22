// Reachability probe only: response headers and the first non-empty body
// chunk. This does not verify media segments, keys, decoding, or smooth play.
import { publicSourceUrl } from './darkbyte_catalog.mjs';
/**
 * @param {string | URL} url
 * @param {{headers?: HeadersInit, timeoutMs?: number, slowMs?: number,
 * validateUrl?: ((value: string) => URL | null) | null,
 * validateFirstChunk?: ((chunk: Uint8Array, status: number) => boolean) | null}} [options]
 * @returns {Promise<{status: "healthy" | "slow" | "failed" | "unknown",
 * latencyMs: number, httpStatus: number, detail: string}>}
 */
export async function probeStreamFirstChunk(url, {
  headers = {}, timeoutMs = 8000, slowMs = 3000, validateFirstChunk = null,
  // Default: only public http(s) targets, manual redirects re-validated per
  // hop. Callers may pass a stricter validator, not a weaker one.
  validateUrl = publicSourceUrl,
} = {}) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  const started = Date.now();
  let reader;
  let response;
  let httpStatus = 0;
  try {
    validateUrl = validateUrl || publicSourceUrl; // B3-40 null cannot disable validation
    if (validateUrl) {
      let target = validateUrl(String(url));
      let hopHeaders = headers;
      for (let hop = 0; target && hop < 4; hop++) {
        response = await fetch(target.href, {
          method: "GET", headers: hopHeaders, redirect: "manual", signal: controller.signal,
        });
        if (![301, 302, 303, 307, 308].includes(response.status)) break;
        const location = response.headers.get("Location");
        await response.body?.cancel();
        response = undefined;
        const next = location ? validateUrl(new URL(location, target).href) : null;
        // B-30: Referer/Origin never follow a cross-origin redirect.
        if (next && next.origin !== target.origin) {
          hopHeaders = { ...hopHeaders };
          for (const name of Object.keys(hopHeaders))
            if (/^(referer|referrer|origin)$/i.test(name)) delete hopHeaders[name];
        }
        target = next;
      }
      if (!response) throw new Error("The media address or redirect is unavailable.");
    } else {
      response = await fetch(url, {
        method: "GET", headers, redirect: "follow", signal: controller.signal,
      });
    }
    httpStatus = response.status;
    if (!response.ok) {
      // Redirects are followed manually above; any other 3xx (300/304)
      // proves nothing about the media body, so it is inconclusive,
      // never "healthy".
      return {
        status: [401, 403, 405, 429].includes(httpStatus) ||
          (httpStatus >= 300 && httpStatus < 400) ? "unknown" : "failed",
        latencyMs: Date.now() - started, httpStatus, detail: `HTTP ${httpStatus}`,
      };
    }
    reader = response.body?.getReader();
    if (!reader) throw new Error("Response body is empty.");
    let chunk;
    do {
      chunk = await reader.read();
      if (chunk.done) throw new Error("Response body is empty.");
    } while (!chunk.value?.byteLength);
    const firstChunk = chunk.value.subarray(0, 65536); // B3-40 slice overshoot
    if (validateFirstChunk && !validateFirstChunk(firstChunk, httpStatus)) {
      throw new Error("Response body is not a valid stream manifest.");
    }
    if (!validateFirstChunk) {
      // An HTML error/parked page with HTTP 200 is not a playable
      // stream. Callers probing an intentional WebView page pass an
      // explicit validator to opt out; everyone else gets
      // "unknown" (inconclusive), not a false "healthy" that ranks
      // a dead line first.
      const contentType = response.headers.get("Content-Type") || "";
      const head = new TextDecoder().decode(firstChunk.subarray(0, 512))
        .trimStart().toLowerCase();
      if (/^text\/html\b/i.test(contentType) ||
          head.startsWith("<!doctype html") || head.startsWith("<html")) {
        return {
          status: "unknown", latencyMs: Date.now() - started, httpStatus,
          detail: "Upstream returned an HTML page, not media.",
        };
      }
    }
    const latencyMs = Date.now() - started;
    return {
      status: latencyMs > slowMs ? "slow" : "healthy", latencyMs, httpStatus,
      detail: "Upstream headers and first body chunk reachable; playback not verified.",
    };
  } catch (error) {
    const message = error instanceof Error ? error.message : String(error);
    // No HTTP response at all (connect timeout, DNS, refused, reset)
    // is inconclusive from this network, matching channel_media_probe:
    // the same line may play on a device/VPN, so do not persist it as
    // a dead line. A stalled body after headers, an empty body, an
    // invalid manifest and an unsafe address stay "failed".
    const inconclusive = !httpStatus &&
      message !== "The media address or redirect is unavailable.";
    return {
      status: inconclusive ? "unknown" : "failed",
      latencyMs: Date.now() - started, httpStatus,
      detail: controller.signal.aborted
        ? (httpStatus ? "First body chunk timed out."
           : "Connection timed out before any HTTP response.")
        : message,
    };
  } finally {
    clearTimeout(timer);
    // Health checks consume only a small prefix, never leave media downloads
    // running after reporting a result. Abort also unblocks a stalled reader.
    controller.abort();
    if (reader) await reader.cancel().catch(() => {});
    else await response?.body?.cancel().catch(() => {});
  }
}
