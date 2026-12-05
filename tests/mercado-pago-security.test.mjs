import test from 'node:test';
import assert from 'node:assert/strict';
import {createHmac,webcrypto} from 'node:crypto';
import {probeMercadoPagoToken,verifyMercadoPagoPaymentSignature} from '../supabase/functions/_shared/mercado-pago-security.mjs';
if(!globalThis.crypto)Object.defineProperty(globalThis,'crypto',{value:webcrypto});
test('token probe only lists payment methods; never creates payment or approves OAuth',async()=>{
 const result=await probeMercadoPagoToken('TEST-fixture',{fetcher:async(url,opts)=>{
  assert.equal(url,'https://api.mercadopago.com/v1/payment_methods');
  assert.equal(opts.method,'GET');
  assert.equal(opts.headers.authorization,'Bearer TEST-fixture');
  assert.equal(opts.redirect,'error');
  return Response.json([{id:'pix',payment_type_id:'bank_transfer',status:'active'},{id:'visa',payment_type_id:'credit_card',status:'active'},{id:'debit',payment_type_id:'debit_card',status:'inactive'}]);
 }});
 assert.deepEqual(result,{token_authenticated:true,pix_available:true,credit_card_available:true,debit_card_available:false,oauth_verified:false,environment_verified:false,homologated:false});
});
test('failed or malformed token probes never report authentication',async()=>{
 await assert.rejects(probeMercadoPagoToken('TEST-fixture',{fetcher:async()=>new Response('',{status:401})}));
 await assert.rejects(probeMercadoPagoToken('TEST-fixture',{fetcher:async()=>Response.json({unexpected:true})}));
 await assert.rejects(probeMercadoPagoToken('bad token',{fetcher:async()=>{assert.fail('must not call network')}}));
});
test('payment webhook verifies signed manifest and rejects substitutions and malformed headers',async()=>{
 const dataId='12345',requestId='req-123',secret='fixture-only',ts='1742505638683';
 const hash=createHmac('sha256',secret).update('id:'+dataId+';request-id:'+requestId+';ts:'+ts+';').digest('hex');
 const signed={dataId,requestId,secret,signature:'ts='+ts+',v1='+hash};
 assert.equal(await verifyMercadoPagoPaymentSignature(signed),true);
 assert.equal(await verifyMercadoPagoPaymentSignature({...signed,dataId:'54321'}),false);
 assert.equal(await verifyMercadoPagoPaymentSignature({...signed,requestId:'req-456'}),false);
 assert.equal(await verifyMercadoPagoPaymentSignature({...signed,secret:'other'}),false);
 assert.equal(await verifyMercadoPagoPaymentSignature({...signed,signature:signed.signature+',ts='+ts}),false);
 assert.equal(await verifyMercadoPagoPaymentSignature({...signed,signature:'ts='+ts+',v1=bad'}),false);
 assert.equal(await verifyMercadoPagoPaymentSignature({...signed,signature:signed.signature.replace(ts,'1742505638684')}),false);
 assert.equal(await verifyMercadoPagoPaymentSignature({...signed,dataId:'abc'}),false);
});
