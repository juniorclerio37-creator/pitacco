import {test} from 'node:test';
import assert from 'node:assert/strict';
import {handleIntegrationBootstrap} from '../cloudflare/integration-bootstrap.mjs';
import {validBootstrapReceipt} from '../revisions/0.12/web/integrationOnboarding.mjs';
const url='https://pitacco.com.br/api/integrations/webhooks/uber-direct/sandbox';
const env={PITACCO_PARTNER_WEBHOOK_RELAY_ENABLED:'true',PITACCO_PARTNER_WEBHOOK_RELAY_KEY:'a'.repeat(43),PITACCO_PARTNER_WEBHOOK_ORIGIN:'https://api.pitacco.com.br'};
test('disabled relay preserves safe bootstrap and never accepts events',async()=>{
 let calls=0;const fetcher=async()=>{calls++;throw Error('unexpected')};
 assert.equal((await handleIntegrationBootstrap(new Request(url),{},fetcher).json()).accepts_events,false);
 assert.equal(handleIntegrationBootstrap(new Request(url,{method:'POST',body:'{}'}),{},fetcher).status,503);
 assert.equal(handleIntegrationBootstrap(new Request(url.replace('sandbox','production'),{method:'POST',body:'{}'}),env,fetcher).status,503);
 assert.equal(calls,0);
});
test('verified upstream readiness does not attest provider approval',async()=>{
 const r=await handleIntegrationBootstrap(new Request(url),env,async(target,o)=>{
  assert.equal(target,'https://api.pitacco.com.br/functions/v1/integration-partner-webhook/uber-direct/sandbox');
  assert.equal(o.redirect,'error');assert.equal(o.headers['x-pitacco-relay-key'],env.PITACCO_PARTNER_WEBHOOK_RELAY_KEY);
  return Response.json({protocol:'pitacco-partner-receiver-v1',provider:'uber-direct',environment:'sandbox',ready:true});
 });
 const d=await r.json();assert.equal(d.accepts_events,true);assert.equal(d.provider_verified,false);assert.equal(validBootstrapReceipt(d,'uber-direct','sandbox'),true);
});
test('POST preserves signed bytes, forwards only allowlisted headers, and does not expose upstream response',async()=>{
 const raw='{"name":"A\\u0026B"}';
 const r=await handleIntegrationBootstrap(new Request(url,{method:'POST',body:raw,headers:{'content-type':'application/json','x-uber-signature':'a'.repeat(64),'authorization':'Bearer attacker','x-pitacco-relay-key':'attacker'}}),env,async(target,o)=>{
  assert.equal(new TextDecoder().decode(o.body),raw);assert.equal(o.headers['x-uber-signature'],'a'.repeat(64));assert.equal(o.headers.authorization,undefined);assert.equal(o.headers['x-pitacco-relay-key'],env.PITACCO_PARTNER_WEBHOOK_RELAY_KEY);
  return Response.json({private:'must not escape'});
 });
 assert.equal(r.status,200);assert.equal(await r.text(),'');
 const invalid=await handleIntegrationBootstrap(new Request(url,{method:'POST',body:'x'.repeat(65537)}),env,async()=>{throw Error('unexpected')});assert.equal(invalid.status,413);
});

test('merchant Lalamove relay uses exact opaque receiver path, preserves bytes and keeps production disabled',async()=>{
 const receiver='ad100000-0000-0000-0000-000000000001';
 const callback='https://pitacco.com.br/api/integrations/webhooks/lalamove/sandbox/'+receiver;
 const merchantEnv={...env,PITACCO_LALAMOVE_MERCHANT_WEBHOOK_RELAY_ENABLED:'true'};
 let calls=0;
 const raw='{"data":{"order":{"orderId":"123"}}}';
 const fetcher=async(target,o)=>{
  calls++;assert.equal(target,'https://api.pitacco.com.br/functions/v1/integration-lalamove-merchant-webhook/sandbox/'+receiver);
  assert.equal(new TextDecoder().decode(o.body),raw);assert.equal(o.headers.authorization,undefined);assert.equal(o.headers['x-pitacco-relay-key'],env.PITACCO_PARTNER_WEBHOOK_RELAY_KEY);
  return new Response(null,{status:200});
 };
 const post=(u)=>new Request(u,{method:'POST',body:raw,headers:{'content-type':'application/json',authorization:'Bearer untrusted','x-pitacco-relay-key':'untrusted'}});
 assert.equal((await handleIntegrationBootstrap(post(callback),env,fetcher)).status,503);
 assert.equal((await handleIntegrationBootstrap(post(callback.replace('/sandbox/','/production/')),merchantEnv,fetcher)).status,503);
 assert.equal((await handleIntegrationBootstrap(new Request(callback),merchantEnv,fetcher)).status,405);
 assert.equal((await handleIntegrationBootstrap(post(callback+'?store=untrusted'),merchantEnv,fetcher)).status,404);
 assert.equal(calls,0);
 assert.equal((await handleIntegrationBootstrap(post(callback),merchantEnv,fetcher)).status,200);
 assert.equal(calls,1);
 assert.equal((await handleIntegrationBootstrap(post(callback),merchantEnv,async()=>new Response(null,{status:503}))).status,503);
});
