import {test} from 'node:test';
import assert from 'node:assert/strict';
import {createUberMerchantTokenManager,uberClientFingerprint} from '../supabase/functions/_shared/integration-uber-merchant-token.mjs';
const start=1775000000000,id='f1000000-0000-0000-0000-000000000001',lease='f2000000-0000-0000-0000-000000000001';
const key=crypto.getRandomValues(new Uint8Array(32));
const base={provider:'uber-direct',environment:'sandbox',storeId:id,revision:1,authorized:true,fields:{customer_id:id,client_id:'fixture-client',client_secret:'fixture-secret'}};
function fixture(){
 let current=structuredClone(base),entry=null,busy=false,calls=0,time=start;
 const cache={
  async claim(){if(entry)return {state:'cached',...entry};if(busy)return {state:'busy'};busy=true;return {state:'refresh',lease_id:lease}},
  async complete(s,l,t){assert.equal(l,lease);busy=false;if(!t)return {committed:false};entry={token_id:l,expires_at:t.expiresAt,envelope:t.envelope};return {committed:true}},
  async invalidate(s,l){if(entry?.token_id!==l)return {invalidated:false};entry=null;return {invalidated:true}}
 };
 const manager=createUberMerchantTokenManager({loadCurrent:async()=>current,cache,keyId:'test-v1',masterKey:key,now:()=>time,fetcher:async(url,o)=>{calls++;assert.equal(url,'https://auth.uber.com/oauth/v2/token');assert.equal(new URLSearchParams(o.body).get('scope'),'eats.deliveries');return Response.json({access_token:'opaque-fixture-token',expires_in:2592000,scope:'eats.deliveries',token_type:'Bearer'})}});
 return {manager,cache,calls:()=>calls,entry:()=>entry,setCurrent:c=>{current=c},setTime:t=>{time=t}};
}
test('reuses encrypted token instead of authenticating per order',async()=>{
 const f=fixture(),a=await f.manager.get(),b=await f.manager.get();
 assert.equal(f.calls(),1);assert.equal(a.accessToken,b.accessToken);assert.equal(a.expiresAt,start+2592000000);
 assert.ok(!JSON.stringify(f.entry()).includes('opaque-fixture-token'));
 assert.equal(await f.manager.invalidate(a),true);
 assert.equal(f.entry(),null);
});
test('parallel refresh requests cannot generate two tokens',async()=>{
 const f=fixture();const results=await Promise.allSettled([f.manager.get(),f.manager.get()]);
 assert.equal(f.calls(),1);assert.ok(results.some(r=>r.status==='fulfilled'));assert.ok(results.some(r=>r.status==='rejected'));
});
test('store, environment and credential revision isolate the token',async()=>{
 const f=fixture();const token=await f.manager.get();
 f.setCurrent({...base,storeId:'f1000000-0000-0000-0000-000000000002'});
 await assert.rejects(f.manager.get(),/credential_decryption_failed/);
 assert.equal(await f.manager.invalidate(token),false);
 f.setCurrent({...base,revision:2});
 await assert.rejects(f.manager.get(),/credential_decryption_failed/);
 f.setCurrent({...base,environment:'production'});
 await assert.rejects(f.manager.get(),/credential_decryption_failed/);
 f.setCurrent({...base,authorized:false});
 await assert.rejects(f.manager.get(),/credential_context_unavailable/);
 assert.equal(f.calls(),1);
});
test('client fingerprint shares budget identity across environments, not secrets',async()=>{
 const f=await uberClientFingerprint('fixture-client');
 assert.match(f,/^[a-f0-9]{64}$/);assert.notEqual(f,await uberClientFingerprint('other-client'));
});
