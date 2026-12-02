import test from 'node:test';
import assert from 'node:assert/strict';
import {createCandidateTest} from '../supabase/functions/pitacco-provider-candidate-test/handler.mjs';
const origin='https://admin.pitacco.com.br',url='http://api-gw:8000';
const req=(provider='asaas_production',token='user-fixture')=>new Request(url,{method:'POST',headers:{origin,authorization:'Bearer '+token},body:JSON.stringify({provider})});
function fixture({allowed=true,authenticated=true}={}){
 const calls=[];
 const handler=createCandidateTest({url,serviceKey:'service-fixture',fetcher:async(target,options)=>{
  const u=String(target);calls.push(u);
  if(u.endsWith('/auth/v1/user'))return Response.json({}, {status:authenticated?200:401});
  if(u.endsWith('/pitacco_provider_candidate_status'))return Response.json([], {status:allowed?200:403});
  if(u.endsWith('/pitacco_provider_candidate_read'))return Response.json({revision:'fixture-revision',credentials:{api_key:'secret-fixture',webhook_token:'webhook-fixture',client_id:'client-fixture',client_secret:'secret-fixture',api_token:'secret-fixture',access_token:'secret-fixture'}});
  if(u.endsWith('/finance/balance'))return Response.json({balance:123});
  if(u.includes('/oauth2/application/'))return Response.json({client_id:'client-fixture'});
  if(u.endsWith('/v1/payment_methods'))return Response.json([]);
  if(u.endsWith('/oauth/token'))return Response.json({accessToken:'private-token-fixture'});
  throw Error('unexpected target');
 }});
 return {handler,calls};
}
test('owner gate prevents secret lookup and provider requests',async()=>{
 const f=fixture({allowed:false});assert.equal((await f.handler(req())).status,403);assert.equal(f.calls.length,2);
 const invalid=fixture({authenticated:false});assert.equal((await invalid.handler(req())).status,401);assert.equal(invalid.calls.length,1);
});
test('provider check reports only authentication and never activates',async()=>{
 const f=fixture();for(const p of ['asaas_production','asaas_sandbox','ifood_production','ifood_test']){
 const r=await f.handler(req(p));assert.equal(r.status,200);const d=await r.json();assert.equal(d.authenticated,true);assert.equal(d.active,false);assert.doesNotMatch(JSON.stringify(d),/secret-fixture|private-token-fixture|balance|webhook-fixture/);}
 assert.ok(f.calls.includes('https://api.asaas.com/v3/finance/balance'));assert.ok(f.calls.includes('https://api-sandbox.asaas.com/v3/finance/balance'));
});
test('unsupported providers cannot select arbitrary Vault keys',async()=>{const f=fixture();assert.equal((await f.handler(req('other'))).status,400);assert.equal(f.calls.length,2);});

test('PagBank and Mercado Pago only perform read-only checks; 99Food never guesses an API',async()=>{const f=fixture();for(const p of ['pagbank_sandbox','mercadopago_production','mercadopago_test']){const r=await f.handler(req(p));assert.equal(r.status,200);assert.equal((await r.json()).authenticated,true);}assert.ok(f.calls.includes('https://sandbox.api.pagseguro.com/oauth2/application/client-fixture'));assert.ok(f.calls.includes('https://api.mercadopago.com/v1/payment_methods'));for(const p of ['99food_sandbox','99food_production','pagbank_production']){const before=f.calls.length;assert.equal((await f.handler(req(p))).status,409);assert.equal(f.calls.length-before,2);}});
