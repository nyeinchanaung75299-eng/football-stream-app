import assert from "node:assert/strict";
import test from "node:test";
import { createTelegramConnect } from "../supabase/functions/_shared/telegram_connect.mjs";

const userId = "11111111-1111-4111-8111-111111111111";
const env = {
  SUPABASE_URL: "https://project.supabase.co",
  SUPABASE_ANON_KEY: "test-public-key",
  TG_VIEWER_BOT_TOKEN: "viewer-token-fixture",
  TG_ADMIN_BOT_TOKEN: "admin-token-fixture",
  TG_VIEWER_WEBHOOK_SECRET: "viewer_secret_123456789012345678901234",
  TG_ADMIN_WEBHOOK_SECRET: "admin_secret_1234567890123456789012345",
  TG_ADMIN_USER_IDS: "4242",
};
let fixtureSeq = 0;
function fixture({role="admin", tokenValid=true, botMatch=true, envOverrides={}} = {}) {
  // Each scenario is a different session: unique bearer token, so the
  // backend admin-verify cache (B3-47, token-keyed) cannot leak an
  // earlier scenario's admin result into a non-admin/forged one.
  const sessionToken = "Bearer session-fixture-" + (++fixtureSeq);
  const calls = [];
  const fetcher = async (url, options={}) => {
    calls.push({url:String(url),headers:options.headers || {},method:options.method || "GET",body:options.body});
    if (url === env.SUPABASE_URL + "/rest/v1/rpc/check_source_match_admin_session") {
      if (!tokenValid) return Response.json({error:"no user"},{status:401});
      return Response.json(role === "admin" ? "admin" : "forbidden");
    }
    const method = String(url).split("/").at(-1);
    if (method === "getMe") {
      const isViewer = String(url).includes("viewer-token-fixture");
      return Response.json({ok:true,result:{username:botMatch?(isViewer?"NCAFootballViewer_bot":"NCAPrivate_bot"):"Unrelated_bot"}});
    }
    if (["setWebhook","setMyCommands","deleteMyCommands","setChatMenuButton"].includes(method))
      return Response.json({ok:true,result:true});
    if (method === "getWebhookInfo") return Response.json({ok:true,result:{url:
      env.SUPABASE_URL + "/functions/v1/" +
      (String(url).includes("viewer-token-fixture") ? "telegram-viewer" : "telegram-admin"),
      pending_update_count: 0}});
    throw new Error("Unexpected request");
  };
  const handler=createTelegramConnect({...env,...envOverrides},fetcher);
  function request(auth=sessionToken) {
    return new Request("https://endpoint.invalid/connect",{
      method:"POST",headers:auth?{Authorization:auth}:{},body:"{}",
    });
  }
  return {calls,handler,request};
}

test("registers both BotFather usernames and webhook endpoints under verified Admin",async()=>{
  const f=fixture();
  const response=await f.handler(f.request());
  assert.equal(response.status,200);
  const bots=(await response.json()).bots;
  assert.deepEqual(bots.map(b=>[b.bot,b.connected,b.webhook_url_ok]),
    [["Viewer",true,true],["Admin",true,true]]);
  assert.equal(bots[1].admin_allowlist_configured,true);
  const webhooks=f.calls.filter(c=>c.url.endsWith("/setWebhook"));
  assert.equal(webhooks.length,2);
  const commands=f.calls.filter(c=>c.url.endsWith("/setMyCommands"));
  // NEW-T6: viewer default + viewer default(my) + admin per-chat;
  // stale broad/language scopes are deleteMyCommands calls.
  assert.equal(commands.length,3);
  const parsed=commands.map(c=>JSON.parse(c.body));
  const viewerCommands=parsed.find(b=>b.scope?.type==="default"&&!b.language_code).commands;
  const viewerMy=parsed.find(b=>b.scope?.type==="default"&&b.language_code==="my");
  assert.ok(viewerMy.commands.some(c=>c.command==="today"&&/ယနေ့/.test(c.description)));
  assert.ok(viewerMy.commands.some(c=>c.command==="fav"));
  const adminCommands=parsed.find(b=>b.scope?.type==="chat").commands;
  assert.equal(parsed.find(b=>b.scope?.type==="chat").scope.chat_id,4242);
  const deletes=f.calls.filter(c=>c.url.endsWith("/deleteMyCommands"))
    .map(c=>JSON.parse(c.body));
  for (const type of ["default","all_private_chats","all_group_chats",
                      "all_chat_administrators"])
    assert.ok(deletes.some(b=>b.scope?.type===type), type);
  assert.ok(deletes.some(b=>b.scope?.type==="all_private_chats"&&b.language_code==="my"));
  assert.ok(deletes.some(b=>b.scope?.type==="chat"&&b.scope.chat_id===4242&&b.language_code==="en"));
  assert.equal(bots[1].admin_command_chats,1);
  assert.equal(bots[1].admin_command_scope_truncated,false);
  assert.ok(viewerCommands.some(c=>c.command==="apk"));
  assert.ok(viewerCommands.some(c=>c.command==="menu"));
  assert.ok(viewerCommands.some(c=>c.command==="reminders"));
  assert.ok(adminCommands.some(c=>c.command==="apk_viewer"));
  assert.ok(adminCommands.some(c=>c.command==="apk_admin"));
  assert.equal(f.calls.filter(c=>c.url.endsWith("/setChatMenuButton")).length,2);
  const submitted=webhooks.map(c=>JSON.parse(c.body));
  assert.notEqual(submitted[0].secret_token,submitted[1].secret_token);
  assert.ok(webhooks.every(c=>c.method==="POST"));
  // #97: only the viewer webhook receives inline_query updates.
  assert.ok(submitted[0].allowed_updates.includes("inline_query"));
  assert.ok(!submitted[1].allowed_updates.includes("inline_query"));
  assert.equal(f.calls.filter(c=>c.url.endsWith("/rest/v1/rpc/check_source_match_admin_session")).length,1);
});

test("no BotFather token is accessed without a valid Supabase bearer token",async()=>{
  const f=fixture();
  const response=await f.handler(f.request(""));
  assert.equal(response.status,401);
  assert.equal(f.calls.length,0);
});

test("a signed-in non-Admin cannot register Telegram webhooks",async()=>{
  const f=fixture({role:"viewer"});
  const response=await f.handler(f.request());
  assert.equal(response.status,403);
  assert.equal(f.calls.filter(c=>c.url.includes("telegram.org")).length,0);
});

test("a forged/expired session cannot register webhooks",async()=>{
  const f=fixture({tokenValid:false});
  const response=await f.handler(f.request());
  assert.equal(response.status,401);
  assert.equal(f.calls.filter(c=>c.url.includes("telegram.org")).length,0);
});

test("missing/short/private duplicate webhook secrets are rejected before Telegram calls",async()=>{
  for(const overrides of [
    {TG_VIEWER_BOT_TOKEN:""},
    {TG_ADMIN_WEBHOOK_SECRET:"short"},
    {TG_ADMIN_WEBHOOK_SECRET:env.TG_VIEWER_WEBHOOK_SECRET},
  ]){
    const f=fixture({envOverrides:overrides});
    const response=await f.handler(f.request());
    assert.equal(response.status,409);
    assert.equal(f.calls.filter(c=>c.url.includes("telegram.org")).length,0);
  }
});

test("wrong BotFather token identity is rejected without registering webhooks",async()=>{
  const f=fixture({botMatch:false});
  const response=await f.handler(f.request());
  assert.equal(response.status,409);
  assert.equal(f.calls.filter(c=>c.url.endsWith("/setWebhook")).length,0);
  const text=JSON.stringify(await response.json());
  assert.doesNotMatch(text,/viewer-token-fixture|admin-token-fixture/);
});

test("only POST can register; OPTIONS has no side effects",async()=>{
  const f=fixture();
  const preflight=await f.handler(new Request("https://endpoint.invalid/connect",{method:"OPTIONS"}));
  assert.equal(preflight.status,204);
  assert.equal(preflight.headers.get("Access-Control-Allow-Origin"),"https://nyeinchanaung75299-eng.github.io");
  const get=await f.handler(new Request("https://endpoint.invalid/connect",{method:"GET"}));
  assert.equal(get.status,405);
  assert.equal(f.calls.length,0);
});
