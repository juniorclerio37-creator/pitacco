import test from 'node:test';
import assert from 'node:assert/strict';
import {webcrypto} from 'node:crypto';
if(!globalThis.crypto)globalThis.crypto=webcrypto;
import {sealCredentials,openCredentials} from '../supabase/functions/_shared/integration-credential-crypto.mjs';
import {createMercadoPagoStoreOAuth} from '../supabase/functions/integration-mercado-pago-store-oauth/handler.mjs';
const store='10000000-0000-4000-8000-000000000001',actor='10000000-0000-4000-8000-000000000002',session='10000000-0000-4000-8000-000000000003',claim='10000000-0000-4000-8000-000000000004';
const key=new Uint8Array(32).fill(5),keyId='test',base={provider:'mercado-pago',environment:'sandbox'};
const cfg={enabled:true,supabaseUrl:'https://supabase.invalid',publicKey:'anon-test',serviceKey:'service-test',keyId,masterKey:key,now:()=>0};
const req=(body,headers={})=>new Request('https://api.pitacco.com.br/functions/v1/integration-mercado-pago-store-oauth',{method:'POST',headers:{origin:'https://app.pitacco.com.br','content-type':'application/json',authorization:'Bearer user-test',...headers},body:JSON.stringify(body)});
test('sandbox disabled and invalid origins fail before any provider calls',async()=>{
 const fetcher=()=>assert.fail('unexpected network call');
 assert.equal((await createMercadoPagoStoreOAuth({...cfg,enabled:false,fetcher})(req({action:'start',store_id:store}))).status,503);
 assert.equal((await createMercadoPagoStoreOAuth({...cfg,fetcher})(req({action:'start',store_id:store},{origin:'https://evil.invalid'}))).status,403);
});
test('unauthorized actor cannot read vault or initiate OAuth',async()=>{
 const calls=[];
 const receiver=createMercadoPagoStoreOAuth({...cfg,fetcher:async(url,o)=>{calls.push(String(url));assert.equal(o.headers.authorization,'Bearer user-test');return new Response(null,{status:403})}});
 assert.equal((await receiver(req({action:'start',store_id:store}))).status,403);
 assert.equal(calls.length,1);assert.match(calls[0],/oauth_authorize$/);
});
test('binds encrypted verifier to store and session; consumes once; never returns tokens',async()=>{
 const platform={...await sealCredentials({client_id:'12345',client_secret:'fake-secret'},{...base,storeId:null,revision:1},keyId,key),revision:1};
 let saved,consumed=false,committed,providerCalls=0;
 const receiver=createMercadoPagoStoreOAuth({...cfg,fetcher:async(url,o)=>{
  const u=new URL(url),n=u.pathname.split('/').at(-1),p=o.body?JSON.parse(o.body):{};
  if(n==='pitacco_mp_store_oauth_authorize'){assert.equal(o.headers.authorization,'Bearer user-test');return Response.json({actor,session_id:session,store_id:store})}
  if(u.hostname==='supabase.invalid')assert.equal(o.headers.authorization,'Bearer service-test');
  if(n==='pitacco_mp_webhook_sandbox_envelope')return Response.json(platform);
  if(n==='pitacco_mp_store_oauth_start'){assert.equal(p.p_store,store);assert.equal(p.p_actor,actor);assert.equal(p.p_session,session);saved=p;return Response.json({started:true,claim})}
  if(n==='pitacco_mp_store_oauth_consume'){if(consumed||p.p_state_hash!==saved.p_state_hash)return new Response(null,{status:403});consumed=true;return Response.json({claim,platform_revision:1,version:1,key_id:saved.p_key_id,iv:saved.p_iv,ciphertext:saved.p_ciphertext})}
  if(n==='token'){providerCalls++;assert.equal(consumed,true);assert.equal(p.test_token,true);assert.equal(p.code,'fake-code');assert.equal(p.client_secret,'fake-secret');assert.match(p.code_verifier,/^[A-Za-z0-9_-]{43}$/);return Response.json({access_token:'fake-access',refresh_token:'fake-refresh',user_id:456,expires_in:3600,scope:'read write offline_access',token_type:'bearer',live_mode:false})}
  if(n==='me'){assert.equal(o.headers.authorization,'Bearer fake-access');return Response.json({id:456})}
  if(n==='pitacco_mp_store_oauth_commit'){assert.equal(p.p_claim,claim);assert.equal(p.p_store,store);assert.equal(p.p_merchant_user_id,'456');committed=await openCredentials({version:1,key_id:p.p_key_id,iv:p.p_iv,ciphertext:p.p_ciphertext},{...base,storeId:store,revision:1},async()=>key);return Response.json({connected:true})}
  assert.fail('unexpected call '+n)
 }});
 const start=await receiver(req({action:'start',store_id:store}));assert.equal(start.status,200);
 const a=await start.json();const state=new URL(a.authorization_url).searchParams.get('state');
 assert.deepEqual(Object.keys(a).sort(),['authorization_url','environment','expires_in_seconds']);
 assert.equal(JSON.stringify(saved).includes(state),false);
 const body={action:'complete',store_id:store,code:'fake-code',state};
 const completed=await receiver(req(body));assert.equal(completed.status,200);
 assert.deepEqual(await completed.json(),{connected:true,environment:'sandbox',payments_enabled:false,split_enabled:false});
 assert.equal(committed.access_token,'fake-access');assert.equal(committed.refresh_token,'fake-refresh');
 assert.equal((await receiver(req(body))).status,409);assert.equal(providerCalls,1);
});
