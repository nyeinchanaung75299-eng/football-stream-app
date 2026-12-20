import { redactTelegramSecrets } from "./telegram_api.mjs";

// Display text for free-text DB fields echoed to Telegram (T33). Control
// characters are stripped and anything that looks like a URL, a ClearKey
// pair, a key assignment or a bot token is redacted, so a pasted credential
// in a channel/team/label field is never forwarded verbatim.
export function safeText(value, limit = 100) {
  return redactTelegramSecrets(String(value ?? ""))
    .replace(/https?:\/\/\S+/gi, "[link removed]")
    .replace(/\b(?:key_id|key_data|license_url|stream_url|referer|origin)\s*[:=]\s*\S+/gi, "[redacted]")
    .replace(/\b[0-9a-f]{32}\b/gi, "[redacted]")
    .replace(/[\u0000-\u001f\u007f]/g, " ")
    .trim()
    .slice(0, limit);
}
