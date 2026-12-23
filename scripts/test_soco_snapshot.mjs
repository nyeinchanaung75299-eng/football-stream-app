import test from 'node:test';
import assert from 'node:assert/strict';
import {readSocoSnapshot,refreshSocoSnapshot} from '../cloudflare/public-api/src/soco_snapshot.mjs';
const now=Date.now();
const fixture=JSON.stringify({code:200,data:[{scheduleId:'new',categoryId:1,hostName:'Arsenal',guestName:'Everton',matchTime:now,stream_url:'secret-stream',key_data:'secret-key'}]});
function env(){const values=new Map();return {values,SOURCE_SNAPSHOTS:{get:async(k,type)=>{const v=values.get(k);return type==='json'&&v?JSON.parse(v):v??null;},put:async(k,v)=>values.set(k,v)}};}
test('scheduled transport failure uses a fixed public browser catalog and stores only normalized metadata',async()=>{
 const e=env();let calls=0;
 e.BROWSER={quickAction:async(action,options)=>{calls++;assert.equal(action,'content');assert.equal(options.url,'https://json.vnres.co/matches.json');assert.equal(options.setJavaScriptEnabled,false);return Response.json({success:true,result:'<pre>matches('+fixture+')</pre>'});}};
 const result=await refreshSocoSnapshot(e,{now,fetcher:async()=>new Response('',{status:502})});
 assert.equal(result.ok,true);assert.equal(result.transport,'browser');assert.equal(calls,1);
 const saved=await readSocoSnapshot(e,{now});assert.equal(saved.matches.length,1);assert(!JSON.stringify(saved).includes('secret-'));
});
test('failed refreshes and ordinary reads do not renew a successful snapshot',async()=>{
 const e=env();await refreshSocoSnapshot(e,{now,fetcher:async()=>new Response(fixture)});
 const before=await readSocoSnapshot(e,{now});
 assert.equal((await refreshSocoSnapshot(e,{now:now+60000,fetcher:async()=>new Response('',{status:502})})).ok,false);
 assert.deepEqual(await readSocoSnapshot(e,{now:now+60000}),before);
 // B2-32: unchanged snapshots keep their generated_at (KV put skipped),
 // so freshness bound is 25 minutes; still finite, never renewed by reads.
 assert.deepEqual(await readSocoSnapshot(e,{now:now+16*60000}),before);
 assert.deepEqual(await readSocoSnapshot(e,{now:now+26*60000}),before); // B3-07 max age 55m
 assert.deepEqual(await readSocoSnapshot(e,{now:now+41*60000}),before);
 assert.equal(await readSocoSnapshot(e,{now:now+56*60000}),null);
});
test('successful empty provider data removes previous matches',async()=>{
 const e=env();await refreshSocoSnapshot(e,{now,fetcher:async()=>new Response(fixture)});
 await refreshSocoSnapshot(e,{now:now+60000,fetcher:async()=>new Response('{"code":200,"data":[]}')});
 assert.deepEqual((await readSocoSnapshot(e,{now:now+60000})).matches,[]);
});
test('browser budget exhaustion never opens a browser or publishes empty success',async()=>{
 const e=env();await e.SOURCE_SNAPSHOTS.put('browser-budget-'+new Date(now).toISOString().slice(0,10),'300000');
 e.BROWSER={quickAction:()=>{assert.fail('budget must block browser launch');}};
 const budget=await refreshSocoSnapshot(e,{now,fetcher:async()=>new Response('',{status:403})});
 assert.equal(budget.ok,false);assert.equal(budget.reason,'daily_browser_budget');assert.equal(budget.kv_puts,0);
 assert.equal(await readSocoSnapshot(e,{now}),null);
});
test('viewer reads are served from in-isolate cache, not a KV get per request',async()=>{
 const e=env();await refreshSocoSnapshot(e,{now,fetcher:async()=>new Response(fixture)});
 let gets=0;const get=e.SOURCE_SNAPSHOTS.get;
 e.SOURCE_SNAPSHOTS.get=async(...args)=>{gets++;return get(...args);};
 for(let i=0;i<20;i++)assert.equal((await readSocoSnapshot(e,{now:now+i*1000})).matches.length,1);
 assert.equal(gets,1);
});
test('unchanged snapshot puts by age 45, never crossing the 55m read window',async()=>{
 const e=env();let puts=0;const put=e.SOURCE_SNAPSHOTS.put;
 e.SOURCE_SNAPSHOTS.put=async(...args)=>{puts++;return put(...args);};
 await refreshSocoSnapshot(e,{now,fetcher:async()=>new Response(fixture)});
 assert.equal(puts,1);
 for(const age of [15,30]){
  const skipped=await refreshSocoSnapshot(e,{now:now+age*60000,fetcher:async()=>new Response(fixture)});
  assert.equal(skipped.unchanged,true);
  assert.equal(puts,1,'unchanged at '+age+'m must skip the KV put');
 }
 const renewed=await refreshSocoSnapshot(e,{now:now+45*60000,fetcher:async()=>new Response(fixture)});
 assert.equal(renewed.unchanged,undefined);
 assert.equal(puts,2,'put must land at 45m, before MAX_AGE 55m');
 assert.equal((await readSocoSnapshot(e,{now:now+56*60000})).matches.length,1);
});
test('browser budget KV put flushes every 30s of browser time, not per attempt (B3-07)',async()=>{
 const e=env();let puts=0;const put=e.SOURCE_SNAPSHOTS.put;
 e.SOURCE_SNAPSHOTS.put=async(...args)=>{puts++;return put(...args);};
 e.BROWSER={quickAction:async()=>Response.json({success:true,
  result:'<pre>matches('+fixture+')</pre>'})};
 const fail=async()=>new Response('',{status:502});
 // Attempt 1: snapshot put only; 6s budget charge stays in-isolate.
 const first=await refreshSocoSnapshot(e,{now,fetcher:fail});
 assert.equal(first.kv_puts,1);assert.equal(puts,1);
 // Attempts 2-4 (unchanged snapshot): no KV puts at all.
 for(let i=1;i<=3;i++){
  const skipped=await refreshSocoSnapshot(e,{now:now+i*5*60000,fetcher:fail});
  assert.equal(skipped.unchanged,true);
  assert.equal(skipped.kv_puts,0,'attempt '+(i+1)+' must not put');
 }
 assert.equal(puts,1);
 // Attempt 5 reaches 30s accumulated: exactly one budget flush put.
 const fifth=await refreshSocoSnapshot(e,{now:now+20*60000,fetcher:fail});
 assert.equal(fifth.unchanged,true);
 assert.equal(fifth.kv_puts,1);
 assert.equal(puts,2);
 const budgetKey='browser-budget-'+new Date(now).toISOString().slice(0,10);
 assert.equal(Number(e.values.get(budgetKey)),30000);
});
test('B2-28 budget flush never overwrites a concurrent isolate charge',async()=>{
 // Five browser attempts accumulate 30s and flush; during the fifth,
 // another isolate records its own 45s charge in KV. The flush must
 // add to that value, not write back its stale read + 30s.
 const e=env();
 const budgetKey='browser-budget-'+new Date(now).toISOString().slice(0,10);
 let attempts=0;
 e.BROWSER={quickAction:async()=>{
  attempts++;
  if(attempts===5)e.values.set(budgetKey,'45000');
  return Response.json({success:true,result:'<pre>matches('+fixture+')</pre>'});
 }};
 const fail=async()=>new Response('',{status:502});
 for(let i=0;i<5;i++)
  await refreshSocoSnapshot(e,{now:now+i*5*60000,fetcher:fail});
 assert.equal(Number(e.values.get(budgetKey)),75000);
});
