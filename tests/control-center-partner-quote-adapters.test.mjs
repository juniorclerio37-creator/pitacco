import {test} from 'node:test';
import assert from 'node:assert/strict';
import {createHmac} from 'node:crypto';
import {getUberDirectTestToken,quoteUberDirect,quoteLalamove,decimalBRLCents,lalamoveTestSignature} from '../supabase/functions/_shared/integration-partner-quotes.mjs';
import {compareDeliveryQuotes} from '../supabase/functions/_shared/integration-delivery-quote-comparison.mjs';
const time=1716535425000,now=()=>time;
const base={environment:'sandbox',environmentVerified:true,testFixture:true,externalOrderId:'fixture'};
const address={street:'Rua de teste, 1',city:'Osasco',state:'SP',cep:'06053-020'};
const uber={...base,customerId:'f1000000-0000-0000-0000-000000000001',clientId:'fixture-id',clientSecret:'fixture-secret',accessToken:'fixture-token',pickup:address,dropoff:address};
const stop={address:'Endereço sintético',lat:-23.5,lng:-46.7};
const lala={...base,apiKey:'pk_test_fixture',apiSecret:'sk_test_fixture',serviceType:'MOTORCYCLE',serviceTypeVerified:true,pickup:stop,dropoff:stop};
test('Uber OAuth and quote use official endpoints and integer cents',async()=>{
 const token=await getUberDirectTestToken(uber,{now,fetcher:async(url,o)=>{assert.equal(url,'https://auth.uber.com/oauth/v2/token');assert.equal(new URLSearchParams(o.body).get('scope'),'eats.deliveries');return Response.json({access_token:'token',token_type:'Bearer',scope:'eats.deliveries',expires_in:3600})}});
 assert.equal(token.expiresAt,time+3600000);
 const q=await quoteUberDirect(uber,{now,fetcher:async(url,o)=>{assert.ok(url.endsWith('/delivery_quotes'));assert.equal(o.redirect,'error');assert.equal(JSON.parse(JSON.parse(o.body).pickup_address).country,'BR');return Response.json({kind:'delivery_quote',id:'dqt_fixture',created:new Date(time).toISOString(),expires:new Date(time+600000).toISOString(),fee:890,currency:'brl',duration:30})}});
 assert.equal(q.feeCents,890);assert.equal(q.durationMinutes,30);
});
test('Lalamove HMAC signs exact request and quote with no ETA remains price-comparable',async()=>{
 const raw='{"data":{}}';
 assert.equal(await lalamoveTestSignature({secret:lala.apiSecret,time,body:raw}),createHmac('sha256',lala.apiSecret).update(time+'\r\nPOST\r\n/v3/quotations\r\n\r\n'+raw).digest('hex'));
 const q=await quoteLalamove(lala,{now,fetcher:async(url,o)=>{assert.equal(url,'https://rest.sandbox.lalamove.com/v3/quotations');assert.equal(o.headers.Market,'BR');assert.equal(o.headers.Authorization,'hmac '+lala.apiKey+':'+time+':'+createHmac('sha256',lala.apiSecret).update(time+'\r\nPOST\r\n/v3/quotations\r\n\r\n'+o.body).digest('hex'));return Response.json({data:{quotationId:'quotation1',serviceType:'MOTORCYCLE',expiresAt:new Date(time+300000).toISOString(),priceBreakdown:{total:'7.90',currency:'BRL'},stops:[{stopId:'s1'},{stopId:'s2'}],distance:{value:'1200',unit:'m'}}})}});
 assert.equal(q.feeCents,790);assert.equal(q.durationMinutes,null);assert.equal(decimalBRLCents('7.9'),790);assert.throws(()=>decimalBRLCents('7.999'));
 const b={...q,provider:'uber-direct',feeCents:1000,durationMinutes:30};
 assert.equal(compareDeliveryQuotes([q,b],{environment:'sandbox',externalOrderId:'fixture',now:time})[0].provider,'lalamove');
 assert.equal(compareDeliveryQuotes([q,b],{environment:'sandbox',externalOrderId:'fixture',now:time,priority:'duration'})[0].provider,'uber-direct');
});
test('unverified contexts, production keys and currencies cannot be used',async()=>{
 let calls=0;const opts={now,fetcher:async()=>{calls++;return Response.json({})}};
 await assert.rejects(quoteUberDirect({...uber,environment:'production'},opts),/unverified_context/);
 await assert.rejects(quoteLalamove({...lala,apiKey:'pk_prod_fixture'},opts),/invalid_credentials/);
 await assert.rejects(quoteLalamove({...lala,serviceTypeVerified:false},opts),/invalid_credentials/);
 assert.equal(calls,0);
});
