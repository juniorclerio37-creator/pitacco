import {test} from 'node:test';
import assert from 'node:assert/strict';
import {quote99Entrega} from '../supabase/functions/_shared/integration-99entrega-quote.mjs';
import {compareDeliveryQuotes} from '../supabase/functions/_shared/integration-delivery-quote-comparison.mjs';
const time=1716535425000;
const address={street:'Rua de teste',number:'1',neighborhood:'Bairro teste',city:'Osasco',state:'SP',cep:'06053-020',name:'private',phone:'private'};
const context={environment:'sandbox',environmentVerified:true,testFixture:true,externalOrderId:'fixture-order',vehicle:'moto',pickup:address,dropoff:address,accessToken:'fixture-token',postalKey:'CEP'};
const response=(overrides={})=>Response.json({errno:0,data:{id:'estimate-fixture',fee:800,currency:'R$',created_time:1716535425,expires_time:1716537225,delivery_distance:951,delivery_duration:2,...overrides}});
test('estimate uses exact documented endpoint, fixture addresses and integer money',async()=>{
 const quote=await quote99Entrega(context,{now:()=>time,fetcher:async(url,options)=>{
  assert.equal(url,'https://entrega-api.99app.com/entrega/v1/order/estimate');assert.equal(options.method,'POST');assert.equal(options.redirect,'error');
  const body=JSON.parse(options.body);assert.equal(body.vehicle_type,'entrega_moto');assert.equal(body.pickup_info.structured_address.CEP,address.cep);assert.equal(body.return_type,1);assert.ok(!options.body.includes('private'));return response();
 }});
 assert.equal(quote.feeCents,800);assert.equal(quote.currency,'BRL');assert.equal(quote.durationMinutes,2);assert.equal(quote.expiresAt,1716537225000);
});
test('production, unverified environments and real customer data path cannot invoke estimates',async()=>{
 let calls=0;
 for(const changes of [{environment:'production'},{environmentVerified:false},{testFixture:false},{postalKey:'unknown'}]){
  await assert.rejects(quote99Entrega({...context,...changes},{fetcher:async()=>{calls++;return response()}}),/unverified_context/);
 }assert.equal(calls,0);
});
test('invalid money, expiry, currency, distance or duration rejected',async()=>{
 for(const changes of [{fee:8.5},{currency:'USD'},{expires_time:1716535425},{delivery_distance:-1},{delivery_duration:undefined}]){
  await assert.rejects(quote99Entrega(context,{now:()=>time,fetcher:async()=>response(changes)}),/invalid_response/);
 }
});
test('comparison ranks current quotes only and respects ceiling and chosen priority',()=>{
 const q={provider:'99entrega',environment:'sandbox',externalOrderId:'fixture-order',currency:'BRL',estimateId:'fixture',feeCents:800,durationMinutes:25,createdAt:time,expiresAt:time+600000};
 const quotes=[q,{...q,provider:'uber-direct',feeCents:1100,durationMinutes:10},{...q,provider:'lalamove',feeCents:500,expiresAt:time},{...q,provider:'ifood-shipping',externalOrderId:'other-order',feeCents:100}];
 const opts={environment:'sandbox',externalOrderId:'fixture-order',now:time};
 assert.deepEqual(compareDeliveryQuotes(quotes,opts).map(x=>x.provider),['99entrega','uber-direct']);
 assert.deepEqual(compareDeliveryQuotes(quotes,{...opts,priority:'duration'}).map(x=>x.provider),['uber-direct','99entrega']);
 assert.deepEqual(compareDeliveryQuotes(quotes,{...opts,maxFeeCents:1000}).map(x=>x.provider),['99entrega']);
});
