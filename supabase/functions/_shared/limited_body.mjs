export async function readLimitedText(message, { limit, signal = AbortSignal.timeout(8000) }) {
  const reader = message.body?.getReader();
  if (!reader) return '';
  let size = 0;
  let text = '';
  const decoder = new TextDecoder();
  const cancel = () => { void reader.cancel().catch(() => {}); };
  signal.addEventListener('abort', cancel, { once: true });
  try {
    if (Number(message.headers.get('Content-Length')) > limit) throw new RangeError('Body exceeds the size limit');
    signal.throwIfAborted();
    for (;;) {
      const { value, done } = await reader.read();
      signal.throwIfAborted();
      if (done) return text + decoder.decode();
      size += value.byteLength;
      if (size > limit) throw new RangeError('Body exceeds the size limit');
      text += decoder.decode(value, { stream: true });
    }
  } finally {
    signal.removeEventListener('abort', cancel);
    cancel();
  }
}

/**
 * @param {any} message Request or Response with a readable body.
 * @param {{ limit: number, fallback?: any }} [options]
 * @returns {Promise<any>} Parsed JSON object, or `fallback` on any failure.
 */
export async function readLimitedJson(message, { limit, fallback = null } = {}) {
  try {
    const text = await readLimitedText(message, { limit });
    if (!text) return fallback;
    const value = JSON.parse(text);
    return value && typeof value === 'object' ? value : fallback;
  } catch (_) {
    return fallback;
  }
}
