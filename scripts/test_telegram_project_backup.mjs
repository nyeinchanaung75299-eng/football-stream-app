import test from 'node:test';import assert from 'node:assert/strict';
import {sendProjectBackup} from '../supabase/functions/_shared/telegram_project_backup.mjs';
const bytes=new Uint8Array([80,75,3,4,1,2]);
const digest=Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256',bytes)),v=>v.toString(16).padStart(2,'0')).join('');
const manifest={filename:'NCA-project-source.zip',source_commit:'a'.repeat(40),scope:'source-and-recovery-instructions',size_bytes:bytes.length,sha256:digest};
test('verified bytes are uploaded only after fixed manifest/hash/size checks',async()=>{
 const urls=[];await sendProjectBackup({chatId:123,token:'fixture-token',fetcher:async(url,options)=>{
  urls.push(url);if(url.endsWith('.json'))return Response.json(manifest);if(url.endsWith('.zip'))return new Response(bytes);
  assert.equal(options.body.get('chat_id'),'123');assert.match(options.body.get('caption'),/NOT included/);return Response.json({ok:true});
 }});assert.equal(urls.length,3);
});
test('wrong hash never reaches Telegram',async()=>{
 let uploads=0;await assert.rejects(sendProjectBackup({chatId:124,token:'fixture-token',fetcher:async url=>{
  if(url.endsWith('.json'))return Response.json({...manifest,sha256:'0'.repeat(64)});if(url.endsWith('.zip'))return new Response(bytes);uploads++;return Response.json({ok:true});
 }}));assert.equal(uploads,0);
});
test('arbitrary filenames cannot turn backup into a URL fetcher',async()=>{
 let calls=0;await assert.rejects(sendProjectBackup({chatId:125,token:'fixture-token',fetcher:async()=>{calls++;return Response.json({...manifest,filename:'https://elsewhere.example/data'});}}));assert.equal(calls,1);
});
import {createTelegramHandler} from '../supabase/functions/_shared/nca_private_admin_bot.mjs';
test('unpaired users and groups cannot trigger a source download or database call',async()=>{
 for(const message of [{chat:{id:456,type:'private'},from:{id:456}},{chat:{id:-123,type:'group'},from:{id:123}}]){
  let calls=0;const handler=createTelegramHandler({mode:'admin',env:{TG_ADMIN_BOT_TOKEN:'fixture-token',TG_ADMIN_WEBHOOK_SECRET:'fixture-secret',TG_ADMIN_USER_IDS:'123',SUPABASE_URL:'https://db.example',SUPABASE_SERVICE_ROLE_KEY:'fixture-service'},fetcher:async()=>{calls++;throw Error('Unexpected network');}});
  const response=await handler(new Request('https://bot.example',{method:'POST',headers:{'Content-Type':'application/json','X-Telegram-Bot-Api-Secret-Token':'fixture-secret'},body:JSON.stringify({update_id:1,message:{...message,text:'/backup_source'}})}));
  assert.equal(response.status,200);assert.equal(calls,0);
 }
});

test('the private Admin start menu responds when the update store is unavailable', async () => {
  const sent = [];
  let databaseCalls = 0;
  const handler = createTelegramHandler({
    mode: 'admin',
    env: {
      TG_ADMIN_BOT_TOKEN: 'fixture-token',
      TG_ADMIN_WEBHOOK_SECRET: 'fixture-secret',
      TG_ADMIN_USER_IDS: '123',
      SUPABASE_URL: 'https://db.example',
      SUPABASE_SERVICE_ROLE_KEY: 'fixture-service',
    },
    fetcher: async (input, options) => {
      if (new URL(input).host !== 'api.telegram.org') {
        databaseCalls++;
        return Response.json({}, { status: 503 });
      }
      if (String(input).endsWith('/getMe'))
        return Response.json({ ok: true, result: { username: 'NCAPrivate_bot' } });
      sent.push(JSON.parse(options.body));
      return Response.json({ ok: true });
    },
  });
  const request = (text, secret = 'fixture-secret') => new Request('https://bot.example', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', 'X-Telegram-Bot-Api-Secret-Token': secret },
    body: JSON.stringify({
      update_id: 42,
      message: { text, from: { id: 123 }, chat: { id: 123, type: 'private' } },
    }),
  });

  assert.equal((await handler(request('/start@NCAPrivate_bot'))).status, 200);
  assert.ok(sent.some(message => message.reply_markup?.inline_keyboard && /NCA PRIVATE ADMIN/.test(message.text)));
  assert.ok(databaseCalls <= 1, "at most the one-time menu-cleanup flag check (T-29)");
  assert.equal((await handler(request('/start', 'wrong'))).status, 401);
  assert.equal((await handler(request('/tools'))).status, 200);
  assert.equal((await handler(request('/downloads'))).status, 200);
  assert.ok(databaseCalls <= 1);
  assert.equal((await handler(request('/channels'))).status, 200);
  assert.match(sent.at(-1).text, /temporarily unavailable/);
  const replies = sent.length;
  assert.equal((await handler(request('/subscribe'))).status, 503);
  assert.equal(sent.length, replies);
  // T3-14: /channels is expensive (dedup claim attempted, fails open);
  // /subscribe mutation claim fails closed.
  assert.ok(databaseCalls >= 3);
});

test('T10 private storage is preferred and public feed is not touched',async()=>{
 const urls=[];
 await sendProjectBackup({chatId:126,token:'fixture-token',
  env:{SUPABASE_URL:'https://db.example',SUPABASE_SERVICE_ROLE_KEY:'fixture-service'},
  fetcher:async(url,options)=>{
   urls.push(url);
   if(url.includes('/rest/v1/'))return Response.json(true);
   if(url.includes('/storage/v1/object/project-backups/source-latest.json')){
    assert.equal(options.headers.Authorization,'Bearer fixture-service');
    return Response.json(manifest);
   }
   if(url.includes('/storage/v1/object/project-backups/NCA-project-source.zip'))
    return new Response(bytes);
   if(url.includes('api.telegram.org')||options?.body?.get)return Response.json({ok:true,result:{document:{file_id:'f1'}}});
   throw Error('unexpected url '+url);
  }});
 assert.ok(!urls.some(u=>u.includes('raw.githubusercontent.com')));
});
test('T10 private-only mode never falls back to the public feed',async()=>{
 const urls=[];
 await assert.rejects(sendProjectBackup({chatId:127,token:'fixture-token',
  env:{SUPABASE_URL:'https://db.example',SUPABASE_SERVICE_ROLE_KEY:'fixture-service',PROJECT_BACKUP_PRIVATE_ONLY:'1'},
  fetcher:async(url)=>{
   urls.push(url);
   if(url.includes('/rest/v1/'))return Response.json(true);
   return new Response('not found',{status:404});
  }}),/Private backup unavailable/);
 assert.ok(!urls.some(u=>u.includes('raw.githubusercontent.com')));
});

import {pickEnv,VIEWER_BOT_ENV_KEYS,ADMIN_BOT_ENV_KEYS} from '../supabase/functions/_shared/env_allowlist.mjs';
test('T24 viewer env allowlist excludes admin secrets',()=>{
 const env={SUPABASE_URL:'u',SUPABASE_SERVICE_ROLE_KEY:'s',TG_VIEWER_BOT_TOKEN:'v',TG_ADMIN_BOT_TOKEN:'a',TG_ADMIN_USER_IDS:'1',CRON_SECRET:'c'};
 const viewer=pickEnv(env,VIEWER_BOT_ENV_KEYS);
 assert.equal(viewer.TG_VIEWER_BOT_TOKEN,'v');
 assert.ok(!('TG_ADMIN_BOT_TOKEN' in viewer));
 assert.ok(!('TG_ADMIN_USER_IDS' in viewer));
 assert.ok(!('CRON_SECRET' in viewer));
 const admin=pickEnv(env,ADMIN_BOT_ENV_KEYS);
 assert.equal(admin.TG_ADMIN_BOT_TOKEN,'a');
 assert.ok(!('TG_VIEWER_BOT_TOKEN' in admin));
});
