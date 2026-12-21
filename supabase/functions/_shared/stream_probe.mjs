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
      for (let hop = 0; target && hop < 4; hop++) {
        response = await fetch(target.href, {
          method: "GET", headers, redirect: "manual", signal: controller.signal,
        });
        if (![301, 302, 303, 307, 308].includes(response.status)) break;
        const location = response.headers.get("Location");
        await response.body?.cancel();
        response = undefined;
        target = location ? validateUrl(new URL(location, target).href) : null;
      }
      if (!response) throw new Error("The media address or redirect is unavailable.");
    } else {
      response = await fetch(url, {
        method: "GET", headers, redirect: "follow", signal: controller.signal,
      });
    }
    httpStatus = response.status;
    if (!response.ok && !(httpStatus >= 300 && httpStatus < 400)) {
      return {
        status: [401, 403, 405, 429].includes(httpStatus) ? "unknown" : "failed",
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
    const latencyMs = Date.now() - started;
    return {
      status: latencyMs > slowMs ? "slow" : "healthy", latencyMs, httpStatus,
      detail: "Upstream headers and first body chunk reachable; playback not verified.",
    };
  } catch (error) {
    return {
      status: "failed", latencyMs: Date.now() - started, httpStatus,
      detail: controller.signal.aborted ? "First body chunk timed out."
        : error instanceof Error ? error.message : String(error),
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
