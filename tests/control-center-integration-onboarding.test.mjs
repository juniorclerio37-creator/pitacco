import {test} from 'node:test';
import assert from 'node:assert/strict';
import {onboardingFor,proposedWebhookUrl,validBootstrapReceipt} from '../revisions/0.12/web/integrationOnboarding.mjs';
import {bootstrapUrl,handleIntegrationBootstrap} from '../cloudflare/integration-bootstrap.mjs';
test('99Food webhook precedes provider registration and credentials; other providers have their own sequence',()=>{
 const steps=onboardingFor('99food').steps;
 assert.equal(steps[0].title,'Webhook');
 assert.equal(steps[1].title,'Cadastro no fornecedor');
 assert.equal(steps[2].title,'Credenciais');
 assert.equal(onboardingFor('99entrega').steps[0].title,'Cadastro no fornecedor');
 assert.equal(onboardingFor('mercado-pago').steps[1].title,'Retorno OAuth');
 assert.equal(onboardingFor('toString'),null);
});
const sandbox99FoodEnv={PITACCO_99FOOD_SANDBOX_RELAY_KEY:'a'.repeat(43)};
const disabled99FoodReceiver=()=>Response.json({
 protocol:'pitacco-99food-receiver-v1',environment:'sandbox',ready:false,
});
test('bootstrap URLs match deployed handler contract and isolate environments',async()=>{
 for(const provider of ['99food','99entrega','uber-direct','lalamove','pagbank','mercado-pago','asaas']){
  const testUrl=proposedWebhookUrl(provider,'sandbox'),liveUrl=proposedWebhookUrl(provider,'production');
  assert.notEqual(testUrl,liveUrl);
  for(const env of ['sandbox','production']){
   const url=proposedWebhookUrl(provider,env);
   assert.equal(url,bootstrapUrl(provider,env));
   const response=await handleIntegrationBootstrap(new Request(url,{headers:{Origin:'https://admin.pitacco.com.br'}}),sandbox99FoodEnv,disabled99FoodReceiver);
   assert.equal(response.status,200);
   assert.equal(response.headers.get('access-control-allow-origin'),'https://admin.pitacco.com.br');
   assert.equal(response.headers.get('cache-control'),'no-store');
   const data=await response.json();
   assert.ok(validBootstrapReceipt(data,provider,env));
   assert.equal(validBootstrapReceipt({...data,provider_verified:true},provider,env),false);
   assert.equal(validBootstrapReceipt({...data,environment:'unknown'},provider,env),false);
   const post=await handleIntegrationBootstrap(new Request(url,{method:'POST',body:'{"event":"fake"}'}));
   assert.equal(post.status,503);
  }
 }
 assert.equal(proposedWebhookUrl('ifood','production'),null);
 assert.equal(proposedWebhookUrl('unknown','production'),null);
 assert.equal(proposedWebhookUrl('99food','other'),null);
});
test('bootstrap rejects unknown routes and never serves unrelated existing routes',async()=>{
 const url=proposedWebhookUrl('99food','sandbox');
 assert.equal(handleIntegrationBootstrap(new Request(url+'?foo=bar')).status,404);
 assert.equal(handleIntegrationBootstrap(new Request(url.replace('99food','unknown'))).status,404);
 assert.equal(handleIntegrationBootstrap(new Request(url,{method:'PUT'})).status,405);
 const crossOrigin=await handleIntegrationBootstrap(new Request(url,{headers:{Origin:'https://example.invalid'}}),sandbox99FoodEnv,disabled99FoodReceiver);
 assert.equal(crossOrigin.headers.get('access-control-allow-origin'),null);
 assert.equal(handleIntegrationBootstrap(new Request('https://pitacco.com.br/cardapio/')),null);
 assert.equal(handleIntegrationBootstrap(new Request(url.replace('pitacco.com.br','app.pitacco.com.br'))),null);
});
