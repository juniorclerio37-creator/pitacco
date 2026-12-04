import {test} from 'node:test';
import assert from 'node:assert/strict';
import {create99EntregaTokenManager} from '../supabase/functions/_shared/integration-99entrega-token-manager.mjs';
const context={provider:'99entrega',environment:'sandbox',storeId:null,revision:1,fields:{client_id:'id-fixture',client_secret:'secret-fixture'}};
const token=(n)=>Response.json({errno:0,data:{access_token:'fixture-'+n,token_type:'Bearer',scope:'entrega.order',expires_in:7200}});
test('token reuse and on-demand renewal deduplicate simultaneous requests',async()=>{
 let time=1000,calls=0;
 const manager=create99EntregaTokenManager({loadCurrent:async()=>context,now:()=>time,fetcher:async()=>token(++calls)});
 const results=await Promise.all(Array.from({length:10},()=>manager.get()));
 assert.equal(calls,1);assert.ok(results.every(t=>t.accessToken==='fixture-1'));
 time+=7140001;assert.equal((await manager.get()).accessToken,'fixture-2');assert.equal(calls,2);
 manager.invalidate('fixture-1');assert.equal((await manager.get()).accessToken,'fixture-2');
 manager.invalidate('fixture-2');assert.equal((await manager.get()).accessToken,'fixture-3');
});
test('authorization and current revision are checked before cache reuse',async()=>{
 let current=context,calls=0;
 const manager=create99EntregaTokenManager({loadCurrent:async()=>current,fetcher:async()=>token(++calls)});
 assert.equal((await manager.get()).accessToken,'fixture-1');
 current={...context,revision:2};assert.equal((await manager.get()).accessToken,'fixture-2');
 current=null;await assert.rejects(manager.get(),/credential_context_unavailable/);
 current={...context,environment:'production'};await assert.rejects(manager.get(),/credential_context_unavailable/);assert.equal(calls,2);
});
test('rotation while a request is pending prevents stale token return',async()=>{
 let current=context,resolve;
 const manager=create99EntregaTokenManager({loadCurrent:async()=>current,fetcher:()=>new Promise(r=>{resolve=r})});
 const promise=manager.get();await Promise.resolve();await Promise.resolve();
 current={...context,revision:2};resolve(token(1));await assert.rejects(promise,/credential_changed/);
});
test('provider failure is not treated as authenticated and does not cache a token',async()=>{
 let calls=0;
 const manager=create99EntregaTokenManager({loadCurrent:async()=>context,fetcher:async()=>++calls===1?new Response(null,{status:503}):token(calls)});
 await assert.rejects(manager.get(),/provider_unavailable/);
 assert.equal((await manager.get()).accessToken,'fixture-2');
});

test('store-scoped token cache cannot use a global or a different store credential',async()=>{
 const store='f7300000-0000-0000-0000-000000000001';let current={...context,storeId:store},calls=0;
 const manager=create99EntregaTokenManager({storeId:store,loadCurrent:async()=>current,fetcher:async()=>token(++calls)});
 assert.equal((await manager.get()).accessToken,'fixture-1');
 for(const wrong of [null,'f7300000-0000-0000-0000-000000000002']){current={...context,storeId:wrong};await assert.rejects(manager.get(),/credential_context_unavailable/);}
 assert.equal(calls,1);
});
