import test from 'node:test';
import assert from 'node:assert/strict';
import {createHmac,webcrypto} from 'node:crypto';
import {handleIntegrationBootstrap} from '../cloudflare/integration-bootstrap.mjs';
import {createMercadoPagoProductionReceiver} from '../supabase/functions/integration-mercado-pago-production-webhook/handler.mjs';
if(!globalThis.crypto)globalThis.crypto=webcrypto;
const now=Date.parse('2026-12-05T12:00:00Z'),ts=String(now),id='123',rid='fixture-prod',secret='production-fixture-secret',key='k'.repeat(43);
const signature='ts='+ts+',v1='+createHmac('sha256',secret).update('id:'+id+';request-id:'+rid+';ts:'+ts+';').digest('hex');
const endpoint='https://pitacco.com.br/api/integrations/webhooks/mercado-pago/production?data.id='+id+'&type=payment';
const env={PITACCO_MP_WEBHOOK_PRODUCTION_RELAY_ENABLED:'true',PITACCO_PARTNER_WEBHOOK_ORIGIN:'https://api.pitacco.com.br',PITACCO_PARTNER_WEBHOOK_RELAY_KEY:key};
test('production receiver remains disabled by default, sandbox flag does not enable it',async()=>{
 const r=await handleIntegrationBootstrap(new Request(endpoint.split('?')[0],{method:'POST'}),{...env,PITACCO_MP_WEBHOOK_PRODUCTION_RELAY_ENABLED:'false',PITACCO_MP_WEBHOOK_SANDBOX_RELAY_ENABLED:'true'},()=>assert.fail('unexpected fetch'));
 assert.equal(r.status,503);
});
test('production relay preserves signed ID, receiver verifies HMAC and persists only receipt',async()=>{
 let records=0;
 const receiver=createMercadoPagoProductionReceiver({enabled:true,now:()=>now,relayKey:key,loadCredential:async()=>({revision:1,secret}),record:async input=>{records++;assert.deepEqual(input,{p_revision:1,p_payment_id:id,p_request_id:rid,p_timestamp:ts});return {recorded:true}},diagnostic:()=>{}});
 const fetcher=async(url,options)=>{
 assert.equal(new URL(url).pathname,'/functions/v1/integration-mercado-pago-production-webhook/production');
 assert.equal(options.headers['x-pitacco-mp-request-id'],rid);assert.equal(options.redirect,'manual');
 return receiver(new Request(url,options));
 };
 const request=()=>new Request(endpoint,{method:'POST',headers:{'x-signature':signature,'x-request-id':rid,'x-pitacco-mp-request-id':'forged'}});
 assert.equal((await handleIntegrationBootstrap(request(),env,fetcher)).status,200);assert.equal(records,1);
 const invalid=new Request(endpoint,{method:'POST',headers:{'x-signature':signature.replace(/.$/,signature.endsWith('0')?'1':'0'),'x-request-id':rid}});
 assert.equal((await handleIntegrationBootstrap(invalid,env,fetcher)).status,401);assert.equal(records,1);
});
