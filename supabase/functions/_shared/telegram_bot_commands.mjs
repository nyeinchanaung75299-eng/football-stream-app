// Public BotFather command descriptions only. Never include tokens or credentials.
// setMyCommands exposes these under Telegram's native /commands menu.
// T29: single source for native menu + in-bot help; every entry must be
// implemented by its handler (asserted in scripts/test_telegram_audit2.mjs).
// T3-36: no duplicate aliases in the menu (/download, /downloads stay as
// typed aliases only), most-used commands first, and commands that need
// an argument say so in their description.
export const BOT_COMMANDS = Object.freeze({
  viewer: [
    {command:"start",description:"Open NCA Viewer menu"},
    {command:"menu",description:"Show all Viewer buttons"},
    {command:"today",description:"Today's football matches"},
    {command:"live",description:"Live football matches"},
    {command:"schedule",description:"Upcoming football schedule"},
    {command:"channels",description:"Available channels"},
    {command:"search",description:"Search matches: /search <team>"},
    {command:"fav",description:"Favorite team alert: /fav <team>"},
    {command:"favs",description:"My favorite teams"},
    {command:"reminders",description:"My match reminders"},
    {command:"apk",description:"Download verified Viewer APK"},
    {command:"build",description:"Check recent build status"},
    {command:"unsubscribe",description:"Cancel all reminders"},
    {command:"forgetme",description:"Delete my reminders and reports"},
    {command:"help",description:"Viewer commands and help"},
  ],
  admin: [
    {command:"start",description:"Open private Admin menu"},
    {command:"menu",description:"Show private Admin buttons"},
    {command:"health",description:"Channel health summary"},
    {command:"readiness",description:"Upcoming match readiness"},
    {command:"matches",description:"Published fixtures"},
    {command:"broadcasts",description:"Match-channel schedule"},
    {command:"channels",description:"Browse channels"},
    {command:"categories",description:"Browse channel categories"},
    {command:"bein",description:"beIN Sports channels"},
    {command:"search",description:"Search channels: /search <name>"},
    {command:"filter",description:"Filter channels: /filter <type|status>"},
    {command:"details",description:"Channel details: /details <channel ID>"},
    {command:"manage",description:"Enable/disable channels"},
    {command:"match",description:"Match details: /match <match ID>"},
    {command:"mapmatch",description:"Map channel: /mapmatch <match ID> <channel ID>"},
    {command:"unmapmatch",description:"Unmap: /unmapmatch <match ID> <channel ID>"},
    {command:"reports",description:"Viewer line reports"},
    {command:"digest",description:"Daily digest: /digest on|off"},
    {command:"highlights",description:"Direct MP4 highlights"},
    {command:"apk",description:"Choose Viewer or Admin APK"},
    {command:"apk_viewer",description:"Download Viewer APK"},
    {command:"apk_admin",description:"Download Admin APK"},
    {command:"backup_source",description:"Download verified project source recovery ZIP"},
    {command:"backup",description:"Backup readiness report"},
    {command:"subscribe",description:"Enable all Admin alerts"},
    {command:"unsubscribe",description:"Disable all Admin alerts"},
    {command:"alerts",description:"Master alert switch: /alerts on|off"},
    {command:"monitor",description:"Stream monitoring alerts: /monitor on|off"},
    {command:"football",description:"Football event alerts: /football on|off"},
    {command:"diagnostics",description:"Bot diagnostics"},
    {command:"testbot",description:"Test Telegram connection"},
    {command:"stats",description:"Database statistics"},
    {command:"logs",description:"Audit and health history"},
    {command:"build",description:"Check recent builds"},
    {command:"security",description:"Admin security status"},
    {command:"tools",description:"Admin tools"},
    {command:"whoami",description:"Find your own Telegram ID"},
    {command:"help",description:"Admin commands and help"},
  ],
});
// Typed aliases that work but are not advertised in the menu (T3-36).
export const BOT_COMMAND_ALIASES = Object.freeze({
  viewer: ["/download", "/unfav"],
  admin: ["/downloads", "/schedule", "/status", "/diag", "/audit",
    "/channelmatch", "/project_backup"],
});

// NEW-T5/#97: Myanmar descriptions for Telegram's native menu, registered
// with language_code "my" so Myanmar users see Myanmar command help.
// Same command set/order as BOT_COMMANDS.viewer (asserted in tests).
export const BOT_COMMANDS_MY = Object.freeze({
  viewer: [
    {command:"start",description:"NCA Viewer menu ဖွင့်ရန်"},
    {command:"menu",description:"Viewer ခလုတ်အားလုံး ပြရန်"},
    {command:"today",description:"ယနေ့ ဘောလုံးပွဲများ"},
    {command:"live",description:"Live ဘောလုံးပွဲများ"},
    {command:"schedule",description:"လာမည့် ပွဲအချိန်ဇယား"},
    {command:"channels",description:"Channel များ"},
    {command:"search",description:"ပွဲရှာရန်: /search <အသင်းအမည်>"},
    {command:"fav",description:"ကြိုက်သောအသင်း သတိပေးရန်: /fav <အသင်း>"},
    {command:"favs",description:"ကြိုက်သောအသင်းများ"},
    {command:"reminders",description:"ပွဲသတိပေးချက်များ"},
    {command:"apk",description:"Viewer APK ဒေါင်းလုဒ်"},
    {command:"build",description:"Build အခြေအနေ စစ်ရန်"},
    {command:"unsubscribe",description:"သတိပေးချက်အားလုံး ပယ်ဖျက်ရန်"},
    {command:"forgetme",description:"ကျွန်ုပ်၏ data ဖျက်ရန်"},
    {command:"help",description:"အကူအညီ"},
  ],
});
