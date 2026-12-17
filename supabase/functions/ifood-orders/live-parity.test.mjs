import test from 'node:test';
import assert from 'node:assert/strict';
import {ifoodVoucherPayment} from './handler.mjs';
import {createShippingTestPoller} from './shipping-events.mjs';

const id='10000000-0000-4000-8000-000000000001';
const merchant='10000000-0000-4000-8000-000000000002';
const order='10000000-0000-4000-8000-000000000003';
const client='10000000-0000-4000-8000-000000000004';
const lease='10000000-0000-4000-8000-000000000005';

test('partial offline voucher collects only the confirmed unpaid amount',()=>{
 const paid={method:'PIX',type:'ONLINE',prepaid:true,value:20,currency:'BRL'};
 const voucher={method:'MEAL_VOUCHER',type:'OFFLINE',prepaid:false,value:15,currency:'BRL',card:{brand:'Ticket'}};
 assert.deepEqual(ifoodVoucherPayment({methods:[paid,voucher],pending:15}),{
  payment_method:'Voucher — Ticket',payment_on_delivery:true,collect_on_delivery:true,amount_to_collect:15});
 for(const bad of [
  {methods:[paid,voucher],pending:35},
  {methods:[{...voucher,currency:'USD'}],pending:15},
  {methods:[{...voucher,prepaid:true}]},
  {methods:[paid,{...voucher,method:'CASH'}]}
 ])assert.deepEqual(ifoodVoucherPayment(bad),{});
});

async function poll({confirmed=true,failEvidence=false,wrongMerchant=false}={}){
 const calls=[];const requests=[];
 const rpc=async(name,args)=>{
  calls.push([name,args]);
  if(name.endsWith('claim_poll'))return [{merchant_id:merchant,lease}];
  if(name.endsWith('order_event_done'))return confirmed;
  if(name.endsWith('finish_evidence')&&failEvidence)throw Error('fixture');
  return {handled:true,duplicate:true};
 };
 const token=async()=>({accessToken:'synthetic-access',clientId:client});
 const fetcher=async(url,init)=>{
  requests.push([url,init.headers]);
  if(url.endsWith('events:polling'))return new Response(JSON.stringify([{id,merchantId:wrongMerchant?order:merchant,orderId:order,createdAt:'2026-12-17T12:00:00Z',fullCode:'PLACED'}]),{status:200});
  return new Response(null,{status:204});
 };
 await createShippingTestPoller({rpc,token,fetcher,enqueue:async()=>{},process:async()=>{},logger:{warn(){}}}).poll();
 return {calls,requests};
}

test('shipping poll keeps credential identity, merchant scoping and durable ACK evidence',async()=>{
 const {calls,requests}=await poll();
 assert.equal(requests.length,2);
 assert.equal(requests[0][1]['x-polling-merchants'],merchant);
 const evidence=calls.find(([n])=>n.endsWith('finish_evidence'))[1];
 assert.equal(evidence.p_client,client);
 assert.equal(evidence.p_attempts[0].duplicate,true);
 assert.equal(evidence.p_attempts[0].ack_http,204);
 assert.equal(evidence.p_acked,1);
 assert.equal(evidence.p_ok,true);
});

test('unprocessed order or different merchant cannot be acknowledged',async()=>{
 for(const opts of [{confirmed:false},{wrongMerchant:true}]){
  const {calls,requests}=await poll(opts);
  assert.equal(requests.length,1);
  const proof=calls.find(([n])=>n.endsWith('finish_evidence'))[1];
  assert.equal(proof.p_acked,0);
  assert.equal(proof.p_ok,false);
 }
});

test('evidence service failure still releases the test lease',async()=>{
 const {calls}=await poll({failEvidence:true});
 assert.ok(calls.some(([n,p])=>n.endsWith('finish_poll')&&p.p_lease===lease&&p.p_acked===1));
});

import {createIfoodShippingVaultReader} from '../_shared/ifood-shipping-vault-runtime.mjs';
import {sealCredentials} from '../_shared/integration-credential-crypto.mjs';

async function vaultFixture(){
 const key=crypto.getRandomValues(new Uint8Array(32));
 const config={
  IFOOD_SHIPPING_TEST_VAULT_CLIENT_ID:client,
  IFOOD_SHIPPING_TEST_VAULT_REVISION:'2',
  IFOOD_PRODUCTION_CLIENT_ID:merchant,
  IFOOD_PRODUCTION_CLIENT_SECRET:'synthetic-production',
  PITACCO_INTEGRATION_MASTER_KEY_ID:'test-key',
  PITACCO_INTEGRATION_MASTER_KEY:btoa(String.fromCharCode(...key))
 };
 const context={provider:'ifood-shipping',environment:'sandbox',storeId:null,revision:2};
 const envelope={...await sealCredentials({client_id:client,client_secret:'synthetic-test'},context,'test-key',key),revision:2};
 const calls=[];
 const reader=createIfoodShippingVaultReader({env:k=>config[k],rpc:async(n,p)=>{calls.push([n,p]);return envelope;}});
 return {config,envelope,calls,reader};
}

test('real vault reader decrypts only the pinned sandbox credential',async()=>{
 const {reader,calls}=await vaultFixture();
 assert.deepEqual(await reader(),{clientId:client,clientSecret:'synthetic-test',revision:2});
 assert.deepEqual(calls,[['pitacco_ifood_shipping_vault_runtime',{p_revision:2}]]);
});
test('vault refuses overlapping production identity before database access',async()=>{
 const {config,reader,calls}=await vaultFixture();
 config.IFOOD_PRODUCTION_CLIENT_ID=client;
 await assert.rejects(reader,/shipping-vault-activation-invalid/);
 assert.deepEqual(calls,[]);
});
test('vault refuses unexpected revision or key identifier',async()=>{
 for(const k of ['revision','key_id']){
  const {reader,envelope}=await vaultFixture();
  envelope[k]=k==='revision'?3:'different-key';
  await assert.rejects(reader,/shipping-vault-revision-unavailable/);
 }
});
test('vault disabled does not read credentials',()=>{
 assert.equal(createIfoodShippingVaultReader({env:()=>undefined,rpc:()=>assert.fail('unexpected RPC')}),null);
});
