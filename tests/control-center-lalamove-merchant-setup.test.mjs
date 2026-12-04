import {test} from 'node:test';
import assert from 'node:assert/strict';
import {createMerchantLalamoveSetup} from '../supabase/functions/integration-lalamove-merchant-setup/handler.mjs';
import {openCredentials} from '../supabase/functions/_shared/integration-credential-crypto.mjs';
const store='ac200000-0000-0000-0000-000000000001',claim='ac300000-0000-0000-0000-000000000001';
const masterKey=crypto.getRandomValues(new Uint8Array(32)),keyId='test-v1',publicKey='fixture-public',serviceKey='fixture-service',auth='Bearer fixture-manager';
const origin='https://app.pitacco.com.br',url='https://db.example.invalid/functions/v1/integration-lalamove-merchant-setup';
const body=(environment='sandbox')=>({store_id:store,environment,expected_revision:0,confirmed:true,fields:environment==='sandbox'?{api_key:'pk_test_fixture',api_secret:'sk_test_fixture'}:{api_key:'pk_prod_fixture',api_secret:'sk_prod_fixture'}});
const request=(input=body(),headers={})=>new Request(url,{method:'POST',headers:{origin,authorization:auth,'content-type':'application/json',...headers},body:JSON.stringify(input)});
function fixture({deny=false,badClaim=false,providerError=false,commitError=false,environment='sandbox'}={}){
 const calls=[];
 const handler=createMerchantLalamoveSetup({supabaseUrl:'https://db.example.invalid',publicKey,serviceKey,keyId,masterKey,fetcher:async(u,o)=>{
  const path=new URL(u).pathname;calls.push(path);
  if(path.endsWith('/pitacco_lalamove_merchant_setup_claim')){
   assert.equal(o.headers.authorization,auth);assert.equal(o.headers.apikey,publicKey);assert.deepEqual(JSON.parse(o.body),{p_store:store,p_environment:environment,p_revision:0});
   return deny?Response.json({error:'denied'},{status:403}):Response.json({claim,store_id:store,environment:badClaim?'invalid':environment,revision:1});
  }
  if(path==='/v3/cities'){
   assert.equal(new URL(u).origin,environment==='sandbox'?'https://rest.sandbox.lalamove.com':'https://rest.lalamove.com');
   assert.equal(o.method,'GET');assert.equal(o.body,undefined);assert.equal(o.headers.Market,'BR');assert.match(o.headers.Authorization,new RegExp('^hmac pk_'+(environment==='sandbox'?'test':'prod')+'_fixture:[0-9]+:[0-9a-f]{64}$'));
   return providerError?Response.json({error:'private upstream secret'},{status:401}):Response.json({data:[{locode:'BR RIO',name:'Fixture',services:[{key:'MOTORCYCLE'}]}]});
  }
  if(path.endsWith('/pitacco_lalamove_merchant_setup_commit')){
   assert.equal(o.headers.authorization,'Bearer '+serviceKey);assert.equal(o.headers.apikey,serviceKey);
   const p=JSON.parse(o.body);assert.equal(p.p_claim,claim);assert.equal(p.p_store,store);assert.equal(p.p_environment,environment);assert.equal(p.p_city_count,1);
   assert.ok(!o.body.includes(body(environment).fields.api_secret));assert.ok(!o.body.includes(body(environment).fields.api_key));
   assert.deepEqual(await openCredentials({version:1,key_id:p.p_key_id,iv:p.p_iv,ciphertext:p.p_ciphertext},{provider:'lalamove',storeId:store,environment,revision:1},async()=>masterKey),body(environment).fields);
   return commitError?Response.json({message:'private conflict'},{status:409}):Response.json({configured:true,revision:1,webhook_verified:false,dispatch_enabled:false});
  }
  throw Error('unexpected request');
 }});
 return {handler,calls};
}
test('manager approval precedes read-only verification and tenant-bound encryption',async()=>{
 for(const environment of ['sandbox','production']){
  const f=fixture({environment}),r=await f.handler(request(body(environment)));
  assert.equal(r.status,200);const d=await r.json();assert.deepEqual(d,{configured:true,environment,revision:1,authenticated:true,city_count:1,webhook_verified:false,dispatch_enabled:false});
  assert.equal(f.calls.length,3);assert.ok(!JSON.stringify(d).includes('fixture'));
 }
});
test('denied authorization or wrong claim prevents provider contact',async()=>{
 for(const cfg of [{deny:true},{badClaim:true}]){
  const f=fixture(cfg);assert.ok((await f.handler(request())).status>=400);assert.equal(f.calls.length,1);
 }
});
test('failed authentication never stores credentials, commit failure never confirms setup',async()=>{
 const f=fixture({providerError:true});let r=await f.handler(request());assert.equal(r.status,422);assert.equal(f.calls.length,2);assert.ok(!(await r.text()).includes('private upstream'));
 const g=fixture({commitError:true});r=await g.handler(request());assert.equal(r.status,409);assert.equal(g.calls.length,3);assert.ok(!(await r.text()).includes('private conflict'));
});
test('rejects wrong environment credentials, arbitrary fields, foreign origins and missing consent before RPC',async()=>{
 const f=fixture();
 for(const input of [{...body(),environment:'production'},{...body(),confirmed:false},{...body(),expected_revision:1},{...body(),fields:{...body().fields,extra:'x'}}])assert.equal((await f.handler(request(input))).status,400);
 assert.equal((await f.handler(request(body(),{origin:'https://evil.example.invalid'}))).status,403);
 assert.equal((await f.handler(request(body(),{authorization:'Bearer '+serviceKey}))).status,401);
 assert.equal(f.calls.length,0);
});
