import {test} from 'node:test';
import assert from 'node:assert/strict';
import {sealCredentials} from '../supabase/functions/_shared/integration-credential-crypto.mjs';
import {lalamoveAccountFingerprint} from '../supabase/functions/_shared/integration-lalamove-merchant.mjs';
import {registerMerchantLalamoveSandbox} from '../supabase/functions/_shared/integration-lalamove-merchant-registration.mjs';
const time=1775000000000,store='ae100000-0000-0000-0000-000000000001',claim='ae200000-0000-0000-0000-000000000001',receiver='ae300000-0000-0000-0000-000000000001';
const fields={api_key:'pk_test_fixture',api_secret:'sk_test_fixture'},master=crypto.getRandomValues(new Uint8Array(32));
const c={store_id:store,claim,receiver_id:receiver,environment:'sandbox',revision:1,handshake_until:time+90000,account_fingerprint:await lalamoveAccountFingerprint(fields.api_key,'sandbox'),envelope:await sealCredentials(fields,{provider:'lalamove',environment:'sandbox',storeId:store,revision:1},'test-v1',master)};
const callback='https://pitacco.com.br/api/integrations/webhooks/lalamove/sandbox/'+receiver;
function fixture(mode){
 let calls=0,completed=[];
 const opts={now:()=>time,resolveKey:async()=>master,fetcher:async(url,o)=>{
  calls++;assert.equal(url,'https://rest.sandbox.lalamove.com/v3/webhook');assert.equal(o.method,'PATCH');assert.deepEqual(JSON.parse(o.body),{data:{url:callback}});assert.match(o.headers.Authorization,/^hmac pk_test_fixture:[0-9]+:[0-9a-f]{64}$/);
  if(mode==='timeout')throw Error('timeout');
  return Response.json({data:{url:mode==='wrong'?'https://wrong.example.invalid':callback}});
 },finish:async p=>{completed.push(p);return {registration_state:p.p_registered?'registered':'uncertain',events_verified:false,dispatch_enabled:false}}};
 return {opts,calls:()=>calls,completed};
}
test('only confirmed exact URL marks registration; never marks events verified',async()=>{
 const f=fixture();const r=await registerMerchantLalamoveSandbox(c,f.opts);assert.equal(f.calls(),1);assert.deepEqual(r,{registration_state:'registered',events_verified:false,dispatch_enabled:false});
 assert.deepEqual(f.completed,[{p_store:store,p_claim:claim,p_registered:true}]);
});
test('lost response or wrong URL is uncertain; no repeat of write',async()=>{
 for(const mode of ['timeout','wrong']){const f=fixture(mode);assert.equal((await registerMerchantLalamoveSandbox(c,f.opts)).registration_state,'uncertain');assert.equal(f.calls(),1);assert.equal(f.completed[0].p_registered,false)}
});
test('production, expired claim and mismatched account never send write',async()=>{
 const f=fixture();for(const v of [{...c,environment:'production'},{...c,handshake_until:time}])await assert.rejects(registerMerchantLalamoveSandbox(v,f.opts),/unverified_context/);
 assert.equal((await registerMerchantLalamoveSandbox({...c,account_fingerprint:'wrong'},f.opts)).registration_state,'uncertain');assert.equal(f.calls(),0);
});
