import test from 'node:test';
import assert from 'node:assert/strict';
import {runMercadoPagoRenewals} from '../supabase/functions/_shared/mercado-pago-oauth-renewal-worker.mjs';
import {sealCredentials,openCredentials} from '../supabase/functions/_shared/integration-credential-crypto.mjs';
const store='00000000-0000-4000-8000-000000000001',claim='00000000-0000-4000-8000-000000000002',keyId='v1',masterKey=new Uint8Array(32).fill(7);
const now=Date.parse('2026-12-06T12:00:00Z'),expires_at=new Date(now+86400000).toISOString();
const ctx=(storeId,revision)=>({provider:'mercado-pago',environment:'production',storeId,revision});
async function fixture({failProvider=false,loseCommit=false,wrongScope=false}={}){
 const merchant={...await sealCredentials({merchant_user_id:'456',live_mode:'true',expires_at,access_token:'APP_USR-fixture-old',refresh_token:'fixture-refresh-old'},ctx(store,1),keyId,masterKey),revision:1};
 const platform={...await sealCredentials({client_id:'123',client_secret:'fixture-secret'},ctx(null,1),keyId,masterKey),revision:1};
 let claimed=false,dispatched=false,posts=0,commits=0,reviews=0,first=null;
 const rpc=async(name,p)=>{
  if(name.endsWith('_due'))return claimed?[]:[{store_id:store,credential_revision:1,expires_at}];
  assert.equal(p.p_store,store);assert.equal(p.p_revision,1);
  if(name.endsWith('_claim')){if(claimed)return null;claimed=true;return {claim_id:claim,store_id:store,credential_revision:1,platform_revision:1,expires_at}}
  assert.equal(p.p_claim,claim);
  if(name.endsWith('_scope')){assert.equal(dispatched,false);dispatched=true;return {claim_id:claim,store_id:store,merchant_user_id:wrongScope?'999':'456',expires_at,merchant,platform}}
  if(name.endsWith('_commit')){
   commits++;if(first)assert.deepEqual(p,first);else first=p;
   const fields=await openCredentials({version:1,key_id:p.p_key_id,iv:p.p_iv,ciphertext:p.p_ciphertext},ctx(store,2),async()=>masterKey);
   assert.equal(fields.merchant_user_id,'456');assert.equal(fields.refresh_token,'fixture-refresh-new');assert.equal(fields.expires_at,p.p_expires_at);
   if(loseCommit&&commits===1)throw Error('lost commit response');
   return {completed:true,revision:2};
  }
  assert.ok(name.endsWith('_review'));reviews++;return true;
 };
 const fetcher=async(url,o)=>{
  assert.equal(dispatched,true);posts++;assert.equal(o.method,'POST');assert.equal(url,'https://api.mercadopago.com/oauth/token');
  if(failProvider)throw Error('fixture timeout');
  return Response.json({access_token:'APP_USR-fixture-new',refresh_token:'fixture-refresh-new',user_id:456,expires_in:2592000,scope:'read write offline_access',token_type:'bearer',live_mode:true});
 };
 return {deps:{enabled:true,rpc,keyId,masterKey,fetcher,now:()=>now},stats:()=>({posts,commits,reviews})};
}
test('renewal worker is off by default',async()=>{
 assert.deepEqual(await runMercadoPagoRenewals({rpc:()=>assert.fail('disabled')}),{selected:0,completed:0,skipped:0,review:0,unconfirmed:0});
});
test('renewal commits encrypted replacement once, replays only database persistence',async()=>{
 const f=await fixture({loseCommit:true});
 const r=await runMercadoPagoRenewals(f.deps);assert.equal(r.completed,1);assert.deepEqual(f.stats(),{posts:1,commits:2,reviews:0});
 assert.equal((await runMercadoPagoRenewals(f.deps)).selected,0);assert.equal(f.stats().posts,1);
});
test('ambiguous provider outcome or mismatched merchant never dispatches again',async()=>{
 for(const [options,posts] of [[{failProvider:true},1],[{wrongScope:true},0]]){
  const f=await fixture(options);const r=await runMercadoPagoRenewals(f.deps);
  assert.equal(r.review,1);assert.deepEqual(f.stats(),{posts,commits:0,reviews:1});
  await runMercadoPagoRenewals(f.deps);assert.equal(f.stats().posts,posts);
 }
});

test('private renewal tick rejects unauthorized, disabled, or user-selected requests',async()=>{
 const {createRenewalTick}=await import('../supabase/functions/integration-mercado-pago-oauth-renewal/handler.mjs');
 const key='a'.repeat(43),url='https://fixture.invalid/renewal';
 let calls=0;
 const renewOne=async()=>{calls++;return {selected:1,completed:1,skipped:0,review:0,unconfirmed:0,internal:'do not expose'}};
 const request=(headers={},extra={})=>new Request(url,{method:'POST',headers,...extra});
 const tick=createRenewalTick({enabled:true,schedulerKey:key,renewOne});
 assert.equal((await createRenewalTick({schedulerKey:key,renewOne})(request())).status,503);
 assert.equal((await tick(request())).status,403);
 assert.equal((await tick(request({'x-pitacco-mp-renewal-key':'b'.repeat(43)}))).status,403);
 assert.equal((await tick(request({'x-pitacco-mp-renewal-key':key},{body:'{}'}))).status,400);
 assert.equal(calls,0);
 const r=await tick(request({'x-pitacco-mp-renewal-key':key}));
 assert.equal(r.status,200);assert.equal(r.headers.get('cache-control'),'no-store');
 assert.deepEqual(await r.json(),{state:'renewed',selected:1,completed:1,skipped:0,review:0,unconfirmed:0});
 assert.equal(calls,1);
});
test('renewal tick does not run concurrent requests in same instance or expose exceptions',async()=>{
 const {createRenewalTick}=await import('../supabase/functions/integration-mercado-pago-oauth-renewal/handler.mjs');
 const key='a'.repeat(43),request=()=>new Request('https://fixture.invalid/renewal',{method:'POST',headers:{'x-pitacco-mp-renewal-key':key}});
 let release;const waiting=new Promise(r=>{release=r});
 const tick=createRenewalTick({enabled:true,schedulerKey:key,renewOne:async()=>{await waiting;throw Error('private fixture')}});
 const first=tick(request());
 assert.equal((await tick(request())).status,409);
 release();const failed=await first;assert.equal(failed.status,503);assert.deepEqual(await failed.json(),{state:'unconfirmed'});
});

test('renewal accepts proxy empty streams but refuses real payloads even with zero declared length',async()=>{
 const {createRenewalTick}=await import('../supabase/functions/integration-mercado-pago-oauth-renewal/handler.mjs');
 const key='a'.repeat(43),url='https://fixture.invalid/renewal';
 let calls=0;
 const tick=createRenewalTick({enabled:true,schedulerKey:key,renewOne:async()=>{
  calls++;return {selected:0,completed:0,skipped:0,review:0,unconfirmed:0};
 }});
 const request=(body,length)=>new Request(url,{method:'POST',headers:{'x-pitacco-mp-renewal-key':key,...(length===undefined?{}:{'content-length':length})},...(body===undefined?{}:{body,duplex:'half'})});
 for(const body of [undefined,'',new ReadableStream({start(c){c.close()}}),new ReadableStream({start(c){c.enqueue(new Uint8Array());c.close()}})]){
  const r=await tick(request(body,'0'));assert.equal(r.status,200);assert.equal((await r.json()).state,'idle');
 }
 for(const [body,length] of [['{}','0'],[' ','0'],['{}',undefined],['','1']]){
  const r=await tick(request(body,length));assert.equal(r.status,400);assert.equal((await r.json()).state,'body_not_allowed');
 }
 const r=await tick(request(new ReadableStream({start(){}}),'0'));
 assert.equal(r.status,400);assert.equal((await r.json()).state,'body_not_allowed');
 assert.equal(calls,4);
});
