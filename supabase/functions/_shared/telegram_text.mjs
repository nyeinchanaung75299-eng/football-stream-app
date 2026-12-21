import { redactTelegramSecrets } from "./telegram_api.mjs";

// Display text for free-text DB fields echoed to Telegram (T33/T3-38).
// Control characters are stripped and anything that looks like a URL
// (with or without scheme), a ClearKey pair, a key assignment (with
// spaces around the separator), a long base64/base64url blob or a bot
// token is redacted, so a pasted credential in a channel/team/label
// field is never forwarded verbatim.
function graphemeSlice(value, limit) {
  try {
    const segmenter = new Intl.Segmenter(undefined, { granularity: "grapheme" });
    let out = "", count = 0;
    for (const part of segmenter.segment(value)) {
      if (count >= limit) break;
      out += part.segment; count++;
    }
    return out;
  } catch (_) {
    return Array.from(value).slice(0, limit).join("");
  }
}
export function safeText(value, limit = 100) {
  const cleaned = redactTelegramSecrets(String(value ?? ""))
    .replace(/https?:\/\/\S+/gi, "[link removed]")
    // Scheme-less host/path, e.g. cdn.example.com/live/key.m3u8?token=...
    .replace(/\b(?:[a-z0-9-]+\.)+[a-z]{2,}\/\S*/gi, "[link removed]")
    .replace(/\b(?:key_id|key_data|license_url|stream_url|referer|origin|api[_-]?key|access[_-]?token|secret|password|passwd|authorization)\s*[:=]\s*\S+/gi, "[redacted]")
    .replace(/\b[0-9a-f]{32}\b/gi, "[redacted]")
    // Long base64/base64url blobs (ClearKey material is 22+ chars; require
    // mixed case/digit so ordinary long words survive).
    .replace(/\b(?=[A-Za-z0-9+/_-]{24,}={0,2}\b)(?=[A-Za-z0-9+/_-]*[a-z])(?=[A-Za-z0-9+/_-]*[A-Z])(?=[A-Za-z0-9+/_-]*\d)[A-Za-z0-9+/_-]{24,}={0,2}\b/g, "[redacted]")
    .replace(/[\u0000-\u001f\u007f]/g, " ")
    .trim();
  return graphemeSlice(cleaned, Math.max(0, limit));
}
