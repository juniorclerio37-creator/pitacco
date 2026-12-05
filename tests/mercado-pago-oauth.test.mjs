import test from 'node:test';
import assert from 'node:assert/strict';
import {webcrypto,createHash} from 'node:crypto';
if(!globalThis.crypto)globalThis.crypto=webcrypto;
import {prepareMercadoPagoSandboxAuthorization,hashMercadoPagoState,exchangeMercadoPagoSandboxCode,MP_REDIRECT_URI} from '../supabase/functions/_shared/mercado-pago-oauth.mjs';
const client_id='12345';
const verifier='a'.repeat(43);
const input={client_id,client_secret:'fake-secret',code:'fake-code',verifier};
const valid={access_token:'fake-access',refresh_token:'fake-refresh',user_id:987654321,token_type:'bearer',scope:'read write offline_access',expires_in:3600,live_mode:false};
test('PKCE uses random state and S256 with fixed callback; no secrets in URL',async()=>{
 const a=await prepareMercadoPagoSandboxAuthorization({client_id}),b=await prepareMercadoPagoSandboxAuthorization({client_id});
 const url=new URL(a.authorization_url),state=url.searchParams.get('state');
 assert.equal(url.origin,'https://auth.mercadopago.com');
 assert.equal(url.searchParams.get('redirect_uri'),MP_REDIRECT_URI);
 assert.equal(url.searchParams.get('platform_id'),'mp');
 assert.equal(url.searchParams.get('code_challenge_method'),'S256');
 assert.equal(url.searchParams.get('code_challenge'),createHash('sha256').update(a.verifier).digest('base64url'));
 assert.equal(a.state_hash,await hashMercadoPagoState(state));
 assert.notEqual(a.state_hash,b.state_hash);
 assert.notEqual(a.verifier,b.verifier);
 assert.equal(url.href.includes(a.verifier),false);
 assert.equal(url.searchParams.has('client_secret'),false);
 await assert.rejects(hashMercadoPagoState('bad'),/invalid_state/);
});
test('exchange explicitly requests test token; result is suitable for encrypted vault only',async()=>{
 const fields=await exchangeMercadoPagoSandboxCode(input,{now:0,fetcher:async(url,o)=>{
  assert.equal(url,'https://api.mercadopago.com/oauth/token');
  assert.equal(o.redirect,'error');
  const body=JSON.parse(o.body);
  assert.equal(body.test_token,true);
  assert.equal(body.code_verifier,verifier);
  assert.equal(body.grant_type,'authorization_code');
  assert.equal(body.redirect_uri,MP_REDIRECT_URI);
  return Response.json(valid);
 }});
 assert.equal(fields.merchant_user_id,'987654321');
 assert.equal(fields.expires_at,'1970-01-01T01:00:00.000Z');
 assert.equal(fields.live_mode,'false');
 assert.equal(Object.values(fields).every(v=>typeof v==='string'),true);
});
test('reject live, unverified mode, inadequate scope, expired or malformed tokens',async()=>{
 for(const patch of [{live_mode:true},{live_mode:undefined},{scope:'read write'},{expires_in:0},{refresh_token:null},{user_id:0},{user_id:9007199254740992},{token_type:'other'}]){
  await assert.rejects(exchangeMercadoPagoSandboxCode(input,{fetcher:async()=>Response.json({...valid,...patch})}),/invalid_token_response|insufficient_scope/);
 }
});
test('redact provider errors and never send invalid inputs',async()=>{
 await assert.rejects(exchangeMercadoPagoSandboxCode(input,{fetcher:async()=>new Response('fake-secret',{status:400})}),/^Error: oauth_exchange_rejected$/);
 await assert.rejects(exchangeMercadoPagoSandboxCode(input,{fetcher:async()=>{throw Error('fake-secret')}}),/^Error: oauth_exchange_unavailable$/);
 await assert.rejects(exchangeMercadoPagoSandboxCode({...input,verifier:'bad'},{fetcher:async()=>assert.fail('network called')}),/invalid_oauth_input/);
});
