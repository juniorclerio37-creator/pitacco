import test from 'node:test';
import assert from 'node:assert/strict';
import {webcrypto} from 'node:crypto';
if(!globalThis.crypto)globalThis.crypto=webcrypto;
import {sealCredentials} from '../supabase/functions/_shared/integration-credential-crypto.mjs';
import {createPixPilotHandler} from '../supabase/functions/integration-mercado-pago-production-pix/handler.mjs';
const store='10000000-0000-4000-8000-000000000001',actor='10000000-0000-4000-8000-000000000002',session='10000000-0000-4000-8000-000000000003',id='10000000-0000-4000-8000-000000000004';
const key=new Uint8Array(32).fill(5),expires_at='2030-01-01T00:00:00.000Z';
const cfg={enabled:true,supabaseUrl:'https://supabase.invalid',publicKey:'anon-test',serviceKey:'service-test',keyId:'v1',masterKey:key,now:()=>0};
const body={action:'create',store_id:store,merchant_user_id:'456',amount_cents:100,confirm:true,payer:{email:'buyer@example.invalid',identification_type:'CPF',identification_number:'12345678901'}};
const req=(data=body,headers={})=>new Request('https://api.pitacco.com.br/functions/v1/integration-mercado-pago-production-pix',{method:'POST',headers:{origin:'https://app.pitacco.com.br','content-type':'application/json',authorization:'Bearer user-test',...headers},body:JSON.stringify(data)});
test('disabled pilot and unauthorized user cannot call provider',async()=>{
 assert.equal((await createPixPilotHandler({...cfg,enabled:false,fetcher:()=>assert.fail('network')})(req())).status,503);
 assert.equal((await createPixPilotHandler({...cfg,fetcher:async(url)=>{assert.equal(new URL(url).hostname,'supabase.invalid');return new Response(null,{status:403})}})(req())).status,403);
});
test('single claimed dispatch, payer HMAC binding, unknown outcome recovery never sends twice',async()=>{
 const credential={...await sealCredentials({access_token:'APP_USR-fixture',live_mode:'true',merchant_user_id:'456',expires_at},{provider:'mercado-pago',environment:'production',storeId:store,revision:1},'v1',key),revision:1};
 let authorized=false,binding,providerCalls=0,unknown=false;
 const attempt={id,store_id:store,merchant_user_id:'456',amount_cents:100,authorized:true,dispatch_state:'claimed'};
 const handler=createPixPilotHandler({...cfg,fetcher:async(url,o)=>{
  const u=new URL(url),n=u.pathname.split('/').at(-1),p=o.body?JSON.parse(o.body):{};
  if(n==='pitacco_mp_production_oauth_authorize')return Response.json({actor,session_id:session,store_id:store});
  if(n==='pitacco_mp_pilot_pix_authorize'){
   assert.equal(o.headers.authorization,'Bearer user-test');if(authorized)return new Response(null,{status:409});authorized=true;binding=p.p_payer_binding;assert.match(binding,/^[0-9a-f]{64}$/);assert.equal(JSON.stringify(p).includes(body.payer.identification_number),false);return Response.json({attempt_id:id,merchant_user_id:'456'});
  }
  if(n==='pitacco_mp_pilot_pix_claim'){assert.equal(p.p_payer_binding,binding);assert.equal(o.headers.authorization,'Bearer service-test');return Response.json({attempt,credential,expires_at})}
  if(n==='payments'){providerCalls++;throw Error('timeout')}
  if(n==='pitacco_mp_pilot_pix_record'){if(p.p_payment_id===null){unknown=true;return Response.json({dispatch_state:'unknown'})}assert.equal(p.p_payment_id,'987');return Response.json({dispatch_state:'recorded',payment_id:'987',payment_status:'approved'})}
  if(n==='pitacco_mp_pilot_pix_read_scope'){assert.equal(unknown,true);return Response.json({attempt:{...attempt,dispatch_state:'unknown',payment_id:null},credential,expires_at})}
  if(n==='search'){assert.equal(o.method,'GET');return Response.json({paging:{total:1},results:[{id:987}]})}
  if(n==='987'){assert.equal(o.method,'GET');return Response.json({id:987,collector_id:456,live_mode:true,external_reference:'pitacco-mp-pilot-'+id,payment_method_id:'pix',currency_id:'BRL',transaction_amount:1,status:'approved'})}
  assert.fail('unexpected '+n);
 }});
 assert.equal((await handler(req({...body,confirm:false}))).status,400);assert.equal(authorized,false);
 assert.equal((await handler(req())).status,409);assert.equal(unknown,true);assert.equal(providerCalls,1);
 assert.equal((await handler(req())).status,409);assert.equal(providerCalls,1);
 const recovered=await handler(req({action:'reconcile',store_id:store,attempt_id:id}));assert.equal(recovered.status,200);assert.equal((await recovered.json()).payment_status,'approved');assert.equal(providerCalls,1);
});

test('explicit replay uses identical original provider payload and key; wrong payer and second replay cannot dispatch',async()=>{
 const credential={...await sealCredentials({access_token:'APP_USR-fixture',live_mode:'true',merchant_user_id:'456',expires_at},{provider:'mercado-pago',environment:'production',storeId:store,revision:1},'v1',key),revision:1};
 let authorized=false,binding,unknown=false,retried=false,recorded=false,requests=[];
 const attempt={id,store_id:store,merchant_user_id:'456',amount_cents:100,authorized:true,dispatch_state:'claimed'};
 const response={id:987,collector_id:456,live_mode:true,external_reference:'pitacco-mp-pilot-'+id,payment_method_id:'pix',currency_id:'BRL',transaction_amount:1,status:'pending',point_of_interaction:{transaction_data:{qr_code:'fixture-qr-code-1234567890',qr_code_base64:'YWJjZA=='}}};
 const handler=createPixPilotHandler({...cfg,fetcher:async(url,o)=>{
  const n=new URL(url).pathname.split('/').at(-1),p=o.body?JSON.parse(o.body):{};
  if(n==='pitacco_mp_production_oauth_authorize')return Response.json({actor,session_id:session,store_id:store});
  if(n==='pitacco_mp_pilot_pix_authorize'){if(authorized)return new Response(null,{status:409});authorized=true;binding=p.p_payer_binding;return Response.json({attempt_id:id,merchant_user_id:'456'})}
  if(n==='pitacco_mp_pilot_pix_claim'){assert.equal(p.p_payer_binding,binding);return Response.json({attempt,credential,expires_at})}
  if(n==='pitacco_mp_pilot_pix_read_scope')return Response.json({attempt:{...attempt,dispatch_state:recorded?'recorded':'unknown',payment_id:recorded?'987':null},credential,expires_at});
  if(n==='search'){assert.equal(o.method,'GET');return Response.json({paging:{total:0},results:[]})}
  if(n==='pitacco_mp_pilot_pix_retry_claim'){if(retried||!unknown||p.p_payer_binding!==binding)return new Response(null,{status:403});retried=true;assert.equal(p.p_attempt,id);return Response.json({attempt,credential,expires_at})}
  if(n==='payments'){requests.push({body:o.body,key:o.headers['X-Idempotency-Key']});if(requests.length===1)throw Error('timeout');assert.equal(requests.length,2);return Response.json(response)}
  if(n==='pitacco_mp_pilot_pix_record'){if(p.p_payment_id===null){unknown=true;return Response.json({dispatch_state:'unknown'})}recorded=true;return Response.json({dispatch_state:'recorded',payment_id:'987',payment_status:'pending'})}
  if(n==='pitacco_mp_pilot_pix_status')return Response.json({ready:true,attempt_id:id,dispatch_state:recorded?'recorded':'unknown'});
  if(n==='pitacco_mp_pilot_pix_retry_status')return Response.json(unknown&&!retried&&!recorded);
  assert.fail('unexpected '+n);
 }});
 assert.equal((await handler(req())).status,409);
 const status=await handler(req({action:'status',store_id:store}));assert.equal((await status.json()).retry_available,true);
 const retry={...body,action:'retry',attempt_id:id};
 assert.equal((await handler(req({...retry,confirm:false}))).status,400);
 assert.equal((await handler(req({...retry,payer:{...body.payer,email:'different@example.invalid'}}))).status,409);
 assert.equal(requests.length,1);
 const r=await handler(req(retry));assert.equal(r.status,200);assert.equal((await r.json()).qr_code,response.point_of_interaction.transaction_data.qr_code);
 assert.deepEqual(requests[0],requests[1]);assert.equal(requests[1].key,id);
 assert.equal((await handler(req(retry))).status,409);assert.equal(requests.length,2);
});
