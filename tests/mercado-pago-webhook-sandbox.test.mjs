import test from 'node:test';
import assert from 'node:assert/strict';
import {createHmac,webcrypto} from 'node:crypto';
import {createMercadoPagoSandboxReceiver} from '../supabase/functions/integration-mercado-pago-webhook/handler.mjs';
import {handleIntegrationBootstrap} from '../cloudflare/integration-bootstrap.mjs';
if(!globalThis.crypto)Object.defineProperty(globalThis,'crypto',{value:webcrypto});
const relayKey='a'.repeat(48),secret='fixture',ts='1742505638683',dataId='12345',requestId='req-1';
const signature='ts='+ts+',v1='+createHmac('sha256',secret).update('id:'+dataId+';request-id:'+requestId+';ts:'+ts+';').digest('hex');
const path='https://api.pitacco.com.br/functions/v1/integration-mercado-pago-webhook/sandbox';
const headers={'x-pitacco-relay-key':relayKey,'x-request-id':requestId,'x-signature':signature};
const args={loadCredential:async()=>({revision:1,secret}),relayKey,enabled:true,now:()=>Number(ts)};
const req=(suffix='?type=payment&data.id='+dataId,overrides={})=>new Request(path+suffix,{method:'POST',headers,...overrides});
test('signed receipt is recorded only after validation, and acknowledgement requires persistence',async()=>{
 let records=0;
 const receiver=createMercadoPagoSandboxReceiver({...args,record:async(p)=>{records++;assert.deepEqual(p,{p_revision:1,p_payment_id:dataId,p_request_id:requestId,p_timestamp:ts});return {recorded:true}}});
 assert.equal((await receiver(req())).status,200);
 assert.equal((await receiver(req('?type=payment&data.id=987'))).status,401);
 assert.equal((await receiver(req('?type=payment&data.id=12345&data.id=987'))).status,400);
 assert.equal((await receiver(req(undefined,{headers:{...headers,'x-pitacco-relay-key':'invalid'}}))).status,403);
 assert.equal(records,1);
 assert.equal((await createMercadoPagoSandboxReceiver({...args,record:async()=>({recorded:false})})(req())).status,503);
 assert.equal((await createMercadoPagoSandboxReceiver({...args,enabled:false})(req())).status,503);
});
test('relay uses trusted origin, preserves signed fields and refuses production',async()=>{
 const env={PITACCO_MP_WEBHOOK_SANDBOX_RELAY_ENABLED:'true',PITACCO_PARTNER_WEBHOOK_ORIGIN:'https://api.pitacco.com.br',PITACCO_PARTNER_WEBHOOK_RELAY_KEY:relayKey};
 const publicUrl='https://pitacco.com.br/api/integrations/webhooks/mercado-pago/';
 const receiver=createMercadoPagoSandboxReceiver({...args,record:async()=>({recorded:true})});
 const fetcher=(url,options)=>{assert.equal(options.headers['user-agent'],'Pitacco-Webhook/1.0');assert.equal(options.headers.accept,'application/json');return receiver(new Request(url,options));};
 const health=await handleIntegrationBootstrap(new Request(publicUrl+'sandbox'),env,fetcher);
 assert.equal((await health.json()).accepts_events,true);
 const publicRequest=new Request(publicUrl+'sandbox?type=payment&data.id='+dataId,{method:'POST',headers:{'x-request-id':requestId,'x-signature':signature}});
 assert.equal((await handleIntegrationBootstrap(publicRequest,env,fetcher)).status,200);
 assert.equal((await handleIntegrationBootstrap(new Request(publicUrl+'production',{method:'POST'}),env,()=>assert.fail('production relay'))).status,503);
 assert.equal((await handleIntegrationBootstrap(publicRequest,{...env,PITACCO_PARTNER_WEBHOOK_ORIGIN:'https://evil.example'},()=>assert.fail('untrusted host'))).status,503);
});

test('gateway denial is not a successful readiness receipt and never reveals upstream body',async()=>{
 const env={PITACCO_MP_WEBHOOK_SANDBOX_RELAY_ENABLED:'true',PITACCO_PARTNER_WEBHOOK_ORIGIN:'https://api.pitacco.com.br',PITACCO_PARTNER_WEBHOOK_RELAY_KEY:relayKey};
 const req=new Request('https://pitacco.com.br/api/integrations/webhooks/mercado-pago/sandbox',{headers:{Origin:'https://admin.pitacco.com.br'}});
 const denied=await handleIntegrationBootstrap(req,env,async()=>new Response('error code: 1010',{status:403}));
 assert.equal(denied.status,503);
 assert.deepEqual(await denied.json(),{error:'receiver_gateway_response',upstream_status:403});
 assert.equal(denied.headers.get('Access-Control-Allow-Origin'),'https://admin.pitacco.com.br');
 const jsonDenied=await handleIntegrationBootstrap(req,env,async()=>Response.json({error:'forbidden'},{status:403}));
 assert.equal(jsonDenied.status,503);
 assert.deepEqual(await jsonDenied.json(),{error:'receiver_not_confirmed',upstream_status:403});
});

test('rejection diagnostics distinguish causes without logging credentials or accepting invalid events',async()=>{
 const reasons=[];
 const receiver=createMercadoPagoSandboxReceiver({...args,diagnostic:r=>reasons.push(r),record:async()=>assert.fail('invalid event persisted')});
 for(const [changes,reason] of [
  [{'x-signature':''},'signature_missing'],
  [{'x-request-id':''},'request_id_missing'],
  [{'x-request-id':'invalid id'},'request_id_format'],
  [{'x-signature':'ts=bad,v1=bad'},'signature_format'],
  [{'x-signature':signature.replace(ts,'1600000000000')},'timestamp_outside_window'],
  [{'x-signature':signature.replace(ts,'1900000000000')},'timestamp_future'],
  [{'x-signature':signature.replace(/v1=.*/,'v1='+'0'.repeat(64))},'signature_mismatch']
 ]){
  const response=await receiver(req(undefined,{headers:{...headers,...changes}}));
  assert.equal(response.status,401);
  assert.equal(reasons.at(-1),reason);
 }
 const count=reasons.length;
 await receiver(req(undefined,{headers:{...headers,'x-signature':''}}));
 assert.equal(reasons.length,count);
 assert.ok(reasons.every(r=>/^[a-z_]+$/.test(r)));
 assert.ok(!JSON.stringify(reasons).includes(signature));
});
test('relay passes missing signature to sandbox diagnostic without accepting it',async()=>{
 const reasons=[];
 const env={PITACCO_MP_WEBHOOK_SANDBOX_RELAY_ENABLED:'true',PITACCO_PARTNER_WEBHOOK_ORIGIN:'https://api.pitacco.com.br',PITACCO_PARTNER_WEBHOOK_RELAY_KEY:relayKey};
 const receiver=createMercadoPagoSandboxReceiver({...args,diagnostic:r=>reasons.push(r),record:async()=>assert.fail('invalid event persisted')});
 const request=new Request('https://pitacco.com.br/api/integrations/webhooks/mercado-pago/sandbox?type=payment&data.id='+dataId,{method:'POST',headers:{'x-request-id':requestId}});
 const response=await handleIntegrationBootstrap(request,env,(url,options)=>receiver(new Request(url,options)));
 assert.equal(response.status,401);
 assert.deepEqual(reasons,['signature_missing']);
});
