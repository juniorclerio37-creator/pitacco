import test from 'node:test';
import assert from 'node:assert/strict';
import {refreshMercadoPagoProductionToken} from '../supabase/functions/_shared/mercado-pago-production-oauth.mjs';

const input={client_id:'12345',client_secret:'fixture-secret',refresh_token:'fixture-old-refresh',merchant_user_id:'456'};
const valid={access_token:'APP_USR-fixture-rotated',refresh_token:'fixture-new-refresh',user_id:456,expires_in:3600,scope:'read write offline_access',token_type:'bearer',live_mode:true};

test('refresh sends only the official server-side grant and returns both rotated tokens',async()=>{
 let calls=0;
 const fields=await refreshMercadoPagoProductionToken(input,{now:0,fetcher:async(url,o)=>{
  calls++;
  assert.equal(url,'https://api.mercadopago.com/oauth/token');
  assert.equal(o.method,'POST');
  assert.equal(o.redirect,'error');
  assert.deepEqual(JSON.parse(o.body),{client_id:'12345',client_secret:'fixture-secret',grant_type:'refresh_token',refresh_token:'fixture-old-refresh'});
  return Response.json(valid);
 }});
 assert.equal(calls,1);
 assert.deepEqual(fields,{access_token:valid.access_token,refresh_token:valid.refresh_token,merchant_user_id:'456',expires_at:'1970-01-01T01:00:00.000Z',scope:'read write offline_access',live_mode:'true'});
});

test('reject incomplete, foreign, sandbox, or insufficiently scoped refreshed credentials',async()=>{
 for(const patch of [{user_id:457},{live_mode:false},{access_token:'TEST-fixture'},{refresh_token:''},{expires_in:0},{scope:'read write'},{token_type:'basic'}]){
  let calls=0;
  await assert.rejects(refreshMercadoPagoProductionToken(input,{fetcher:async()=>{calls++;return Response.json({...valid,...patch})}}));
  assert.equal(calls,1);
 }
});

test('provider refusal and ambiguous outcome do not retry or expose provider details',async()=>{
 for(const [fetcher,message] of [
  [async()=>new Response('fixture-secret', {status:400}),'oauth_refresh_rejected'],
  [async()=>new Response('fixture-secret', {status:401}),'oauth_refresh_rejected'],
  [async()=>new Response('fixture-secret', {status:429}),'oauth_refresh_outcome_unknown'],
  [async()=>new Response('fixture-secret', {status:503}),'oauth_refresh_outcome_unknown'],
  [async()=>new Response('not JSON'),'oauth_refresh_outcome_unknown'],
  [async()=>{throw Error('fixture-secret')},'oauth_refresh_outcome_unknown']
 ]){
  let calls=0;
  await assert.rejects(refreshMercadoPagoProductionToken(input,{fetcher:async()=>{calls++;return fetcher()}}),{message});
  assert.equal(calls,1);
 }
});

test('invalid local credentials never reach provider',async()=>{
 for(const patch of [{client_id:'abc'},{client_secret:''},{refresh_token:'two words'},{merchant_user_id:'0'}]){
  await assert.rejects(refreshMercadoPagoProductionToken({...input,...patch},{fetcher:async()=>assert.fail('unexpected request')}),{message:'invalid_refresh_input'});
 }
});
