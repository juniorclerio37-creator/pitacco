import test from 'node:test';
import assert from 'node:assert/strict';
import {loadFirebaseAccount} from '../supabase/functions/courier-push/firebase-account.mjs';
import {createCourierPush} from '../supabase/functions/courier-push/handler.mjs';
const old={project_id:'legacy-fixture'},next={project_id:'new-fixture'};
const url='http://api-gw:8000';
test('Vault overrides legacy and disable never falls back',async()=>{
 const get=v=>async()=>Response.json(v);
 assert.equal(await loadFirebaseAccount(url,'fixture',old,get(null)),old);
 assert.deepEqual(await loadFirebaseAccount(url,'fixture',old,get({enabled:true,account:next})),next);
 assert.equal(await loadFirebaseAccount(url,'fixture',old,get({enabled:false})),null);
 await assert.rejects(()=>loadFirebaseAccount(url,'fixture',old,async()=>new Response(null,{status:503})));
});
test('unauthorized sender cannot read credential; failed lookup cannot claim jobs',async()=>{
 let reads=0,calls=0;
 const h=createCourierPush({url,serviceKey:'fixture',cronSecret:'cron-fixture',account:old,
 loadAccount:async()=>{reads++;throw Error('vault');},fetcher:async()=>{calls++;throw Error('unexpected');}});
 const req=t=>new Request(url,{method:'POST',headers:{authorization:'Bearer '+t}});
 assert.equal((await h(req('wrong'))).status,401);assert.equal(reads,0);
 assert.equal((await h(req('cron-fixture'))).status,503);assert.equal(reads,1);assert.equal(calls,0);
});
