import {test} from 'node:test';
import assert from 'node:assert/strict';
import {createIntegrationVaultPilot} from '../supabase/functions/integration-vault-pilot/handler.mjs';
import {openCredentials,sealCredentials} from '../supabase/functions/_shared/integration-credential-crypto.mjs';
const masterKey=crypto.getRandomValues(new Uint8Array(32)),claim='f4200000-0000-0000-0000-000000000001';
const config={supabaseUrl:'https://db.example.invalid',publicKey:'public-fixture',serviceKey:'service-fixture',keyId:'v1',masterKey};
const input={action:'save_99entrega_sandbox',expected_revision:0,client_id:'fixture-id',client_secret:'fixture-secret'};
const req=(body=input,origin='https://admin.pitacco.com.br')=>new Request('https://api.example.invalid',{method:'POST',headers:{origin,authorization:'Bearer user-fixture'},body:JSON.stringify(body)});
test('authorization precedes provider call and write; ciphertext is scope-bound and output is redacted',async()=>{
 const calls=[];
 const handler=createIntegrationVaultPilot({...config,fetcher:async(url,options)=>{
  calls.push(String(url));const body=JSON.parse(options.body);
  if(String(url).endsWith('/pitacco_99entrega_vault_claim')){assert.equal(options.headers.authorization,'Bearer user-fixture');assert.deepEqual(body,{p_expected_revision:0});return Response.json({claim,revision:1})}
  if(String(url)==='https://entrega-api.99app.com/oauth/v1/token')return Response.json({errno:0,data:{access_token:'fixture-token',expires_in:7200,scope:'entrega.order',token_type:'Bearer'}});
  assert.equal(options.headers.authorization,'Bearer service-fixture');assert.equal(body.p_claim,claim);
  assert.ok(!JSON.stringify(body).includes('fixture-secret'));
  assert.deepEqual(await openCredentials({version:1,key_id:body.p_key_id,iv:body.p_iv,ciphertext:body.p_ciphertext},{provider:'99entrega',environment:'sandbox',storeId:null,revision:1},async()=>masterKey),{client_id:input.client_id,client_secret:input.client_secret});
  return Response.json({configured:true,revision:1});
 }});
 const r=await handler(req());assert.equal(r.status,200);const text=await r.text();assert.ok(!text.includes('fixture-secret'));assert.ok(!text.includes('fixture-token'));assert.equal(JSON.parse(text).homologated,false);assert.equal(calls.length,3);
});
test('invalid scope, origin, missing key and denied claim fail closed',async()=>{
 let calls=0;const fetcher=async()=>{calls++;return Response.json({error:'denied'},{status:403})};
 const handler=createIntegrationVaultPilot({...config,fetcher});
 assert.equal((await handler(req({...input,store_id:claim}))).status,400);
 assert.equal((await handler(req(input,'https://other.example.invalid'))).status,403);
 assert.equal((await createIntegrationVaultPilot({...config,masterKey:null,fetcher})(req())).status,503);
 assert.equal(calls,0);assert.equal((await handler(req())).status,403);assert.equal(calls,1);
});

test('re-test uses only stored encrypted revision and never accepts browser credentials',async()=>{
 const envelope=await sealCredentials({client_id:input.client_id,client_secret:input.client_secret},{provider:'99entrega',environment:'sandbox',storeId:null,revision:1},'v1',masterKey);
 const calls=[];
 const handler=createIntegrationVaultPilot({...config,fetcher:async(url,options)=>{
  calls.push(String(url));
  const body=JSON.parse(options.body);
  if(String(url).endsWith('/pitacco_99entrega_vault_retest_claim')){assert.equal(options.headers.authorization,'Bearer user-fixture');assert.deepEqual(body,{p_expected_revision:1});return Response.json({claim,revision:1})}
  if(String(url).endsWith('/pitacco_99entrega_vault_retest_read')){assert.equal(options.headers.authorization,'Bearer service-fixture');assert.deepEqual(body,{p_claim:claim});return Response.json({...envelope,revision:1})}
  assert.equal(String(url),'https://entrega-api.99app.com/oauth/v1/token');assert.equal(body.client_secret,input.client_secret);
  return Response.json({errno:0,data:{access_token:'fixture-token',expires_in:7200,scope:'entrega.order',token_type:'Bearer'}});
 }});
 const body={action:'retest_99entrega_sandbox',expected_revision:1};
 assert.equal((await handler(req({...body,client_secret:'override'}))).status,400);
 assert.equal(calls.length,0);
 const r=await handler(req(body));assert.equal(r.status,200);const result=await r.json();assert.equal(result.authenticated,true);assert.equal(result.revision,1);assert.equal(result.homologated,false);
 assert.ok(!JSON.stringify(result).includes('fixture-token'));assert.ok(!JSON.stringify(result).includes('fixture-secret'));assert.equal(calls.length,3);
});

test('99 store save encrypts with exact store scope and preserves global pilot',async()=>{
 const store='f4300000-0000-0000-0000-000000000001',calls=[];
 const handler=createIntegrationVaultPilot({...config,fetcher:async(url,options)=>{
  calls.push(String(url));const body=JSON.parse(options.body);
  if(String(url).endsWith('/pitacco_99entrega_store_vault_claim')){assert.deepEqual(body,{p_store:store,p_expected_revision:0,p_action:'save'});return Response.json({claim,revision:1,store_id:store})}
  if(String(url)==='https://entrega-api.99app.com/oauth/v1/token')return Response.json({errno:0,data:{access_token:'fixture-token',expires_in:7200,scope:'entrega.order',token_type:'Bearer'}});
  assert.deepEqual(await openCredentials({version:1,key_id:body.p_key_id,iv:body.p_iv,ciphertext:body.p_ciphertext},{provider:'99entrega',environment:'sandbox',storeId:store,revision:1},async()=>masterKey),{client_id:input.client_id,client_secret:input.client_secret});
  return Response.json({configured:true,revision:1,store_id:store});
 }});
 const r=await handler(req({...input,action:'save_99entrega_store_sandbox',store_id:store}));
 assert.equal(r.status,200);const d=await r.json();assert.equal(d.store_id,store);assert.equal(d.homologated,false);assert.equal(calls.length,3);
});
test('mismatched store claim never calls provider',async()=>{
 const store='f4300000-0000-0000-0000-000000000001';let calls=0;
 const handler=createIntegrationVaultPilot({...config,fetcher:async()=>{calls++;return Response.json({claim,revision:1,store_id:'f4300000-0000-0000-0000-000000000002'})}});
 assert.equal((await handler(req({...input,action:'save_99entrega_store_sandbox',store_id:store}))).status,503);assert.equal(calls,1);
});
