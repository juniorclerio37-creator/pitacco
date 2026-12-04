import {test} from 'node:test';
import assert from 'node:assert/strict';
import {createUberMerchantSetup} from '../supabase/functions/integration-uber-merchant-setup/handler.mjs';
import {openCredentials} from '../supabase/functions/_shared/integration-credential-crypto.mjs';
const store='af200000-0000-0000-0000-000000000001',claimId='af400000-0000-0000-0000-000000000001',customer='af300000-0000-0000-0000-000000000001',time=1775000000000,keyId='test-v1';
const masterKey=crypto.getRandomValues(new Uint8Array(32));
const fields={customer_id:customer,client_id:'fixture-client',client_secret:'fixture-secret',webhook_signing_key:'fixture-signing-key'};
const input={store_id:store,environment:'sandbox',confirmed:true,fields};
const req=(body=input,origin='https://app.pitacco.com.br')=>new Request('https://db.example.invalid/functions/v1/integration-uber-merchant-setup',{method:'POST',headers:{origin,authorization:'Bearer fixture-manager','content-type':'application/json'},body:JSON.stringify(body)});
function fixture({denied=false,budget=false,wrongCustomer=false,mismatch=false}={}){
 const calls=[],saved=[],ctx={provider:'uber-direct',storeId:store,environment:'sandbox',revision:1};
 const c={claim:claimId,store_id:store,environment:'sandbox',revision:1};
 const handler=createUberMerchantSetup({enabled:true,keyId,masterKey,now:()=>time,
 claim:async(p,auth)=>{calls.push('claim');assert.equal(auth,'Bearer fixture-manager');assert.equal(p.p_store,store);return denied?{}:c},
 begin:async(p)=>{calls.push('begin');assert.equal(p.p_customer,customer);assert.match(p.p_fingerprint,/^[a-f0-9]{64}$/);return {...c,authorized:!budget}},
 fetcher:async(url,o)=>{
  if(url==='https://auth.uber.com/oauth/v2/token'){calls.push('token');assert.equal(o.method,'POST');assert.equal(new URLSearchParams(o.body).get('scope'),'eats.deliveries');return Response.json({access_token:'fixture-token',token_type:'Bearer',scope:'eats.deliveries',expires_in:2592000})}
  calls.push('read');assert.equal(url,'https://api.uber.com/v1/customers/'+customer+'/deliveries?limit=1');assert.equal(o.method,'GET');assert.equal(o.headers.Authorization,'Bearer fixture-token');return wrongCustomer?Response.json({}, {status:403}):Response.json({data:mismatch?[{live_mode:true}]:[]});
 },
 commit:async p=>{
  calls.push('commit');saved.push(p);
  assert.equal(p.p_claim,claimId);assert.equal(p.p_customer,customer);assert.equal(p.p_expires_ms,time+2592000000);
  assert.deepEqual(await openCredentials({version:1,key_id:p.p_key_id,iv:p.p_iv,ciphertext:p.p_ciphertext},ctx,async()=>masterKey),fields);
  const token=await openCredentials({version:1,key_id:p.p_key_id,iv:p.p_token_iv,ciphertext:p.p_token_ciphertext},ctx,async()=>masterKey);
  assert.equal(token.access_token,'fixture-token');assert.equal(token.token_id,claimId);assert.ok(!JSON.stringify(p).includes('fixture-secret'));assert.ok(!JSON.stringify(p).includes('fixture-token'));
  return {configured:true,revision:1,account_verified:true,dispatch_enabled:false};
 }});
 return {handler,calls,saved};
}
test('verifies customer access without dispatch and persists the first token encrypted',async()=>{
 const f=fixture(),r=await f.handler(req());assert.equal(r.status,200);assert.deepEqual(f.calls,['claim','begin','token','read','commit']);assert.deepEqual(await r.json(),{configured:true,revision:1,environment:'sandbox',account_verified:true,environment_verified:false,webhook_verified:false,dispatch_enabled:false});
});
test('denied claims and shared rate limit prevent token issuance',async()=>{
 const a=fixture({denied:true}),b=fixture({budget:true});assert.equal((await a.handler(req())).status,403);assert.equal((await b.handler(req())).status,429);assert.deepEqual(a.calls,['claim']);assert.deepEqual(b.calls,['claim','begin']);
});
test('wrong account or explicit environment mismatch never commits',async()=>{
 for(const cfg of [{wrongCustomer:true},{mismatch:true}]){const f=fixture(cfg);assert.equal((await f.handler(req())).status,422);assert.equal(f.saved.length,0)}
});
test('missing consent and foreign origin rejected before RPC',async()=>{
 const f=fixture();assert.equal((await f.handler(req({...input,confirmed:false}))).status,400);assert.equal((await f.handler(req(input,'https://wrong.example.invalid'))).status,403);assert.equal(f.calls.length,0);
});
