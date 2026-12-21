// Bounded body readers shared by Edge Functions. Request-body callers must
// use strict mode (B2-09): an oversized/malformed admin or cron request is
// an error, never a silent default action. Non-strict mode is only for
// optional upstream payloads where a fallback is genuinely safe.
export class LimitedBodyError extends RangeError {
  constructor(code, status) {
    super(code);
    this.name = "LimitedBodyError";
    this.code = code;
    this.status = status;
  }
}

export async function readLimitedBytes(message, { limit, signal = AbortSignal.timeout(8000) } = {}) {
  const reader = message.body?.getReader();
  if (!reader) return new Uint8Array();
  const chunks = [];
  let size = 0;
  const cancel = () => { void reader.cancel().catch(() => {}); };
  signal?.addEventListener?.("abort", cancel, { once: true });
  try {
    if (Number(message.headers?.get?.("Content-Length")) > limit) {
      throw new LimitedBodyError("body_too_large", 413);
    }
    for (;;) {
      signal?.throwIfAborted?.();
      const { value, done } = await reader.read();
      signal?.throwIfAborted?.();
      if (done) break;
      size += value.byteLength;
      // Count actual streamed bytes: chunked / lying Content-Length bodies
      // cannot bypass the cap (B2-08).
      if (size > limit) throw new LimitedBodyError("body_too_large", 413);
      chunks.push(value);
    }
  } catch (error) {
    if (error instanceof LimitedBodyError) throw error;
    if (signal?.aborted || error?.name === "AbortError" || error?.name === "TimeoutError") {
      throw new LimitedBodyError("body_timeout", 408);
    }
    throw error;
  } finally {
    signal?.removeEventListener?.("abort", cancel);
    cancel();
  }
  const bytes = new Uint8Array(size);
  let offset = 0;
  for (const chunk of chunks) { bytes.set(chunk, offset); offset += chunk.length; }
  return bytes;
}

export async function readLimitedText(message, { limit, signal = AbortSignal.timeout(8000) } = {}) {
  const bytes = await readLimitedBytes(message, { limit, signal });
  return new TextDecoder().decode(bytes);
}

/**
 * @param {any} message Request or Response with a readable body.
 * @param {{ limit: number, fallback?: any, strict?: boolean, allowEmpty?: boolean }} [options]
 * Strict: empty (unless allowEmpty), invalid JSON, non-object, oversized and
 * timed-out bodies throw LimitedBodyError with an HTTP status. Non-strict
 * keeps the historical fallback behaviour for upstream payloads only.
 */
export async function readLimitedJson(message, { limit, fallback = null, strict = false, allowEmpty = false, allowArray = false } = {}) {
  try {
    const text = await readLimitedText(message, { limit });
    if (!text.trim()) {
      if (strict && !allowEmpty) throw new LimitedBodyError("body_empty", 400);
      return fallback;
    }
    let value;
    try { value = JSON.parse(text); } catch {
      if (strict) throw new LimitedBodyError("body_invalid_json", 400);
      return fallback;
    }
    if (!value || typeof value !== "object" || (Array.isArray(value) && !allowArray)) {
      if (strict) throw new LimitedBodyError("body_not_object", 400);
      return fallback;
    }
    return value;
  } catch (error) {
    if (strict) {
      if (error instanceof LimitedBodyError) throw error;
      throw new LimitedBodyError("body_unreadable", 400);
    }
    return fallback;
  }
}

// Convenience for request handlers: returns {body} or {response-ready error}.
export async function readRequestJson(message, { limit, allowEmpty = true } = {}) {
  try {
    return { body: await readLimitedJson(message, { limit, strict: true, allowEmpty, fallback: {} }) };
  } catch (error) {
    return { error: error instanceof LimitedBodyError ? error : new LimitedBodyError("body_unreadable", 400) };
  }
}
