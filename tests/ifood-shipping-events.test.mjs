import test from 'node:test';import assert from 'node:assert/strict';import {createShippingTestPoller} from '../supabase/functions/ifood-orders/shipping-events.mjs';
const m="22222222-2222-4222-8222-222222222222",l="44444444-4444-4444-8444-444444444444",event={"id":"11111111-1111-4111-8111-111111111111","merchantId":"22222222-2222-4222-8222-222222222222","orderId":"33333333-3333-4333-8333-333333333333","fullCode":"REQUEST_DRIVER_SUCCESS","salesChannel":"POS","createdAt":"2026-11-25T14:00:00Z"};
let calls=[];const mock=(fail=false)=>createShippingTestPoller({rpc:async(n,b)=>{calls.push([n,b]);if(n.endsWith('claim_poll'))return [{merchant_id:m,lease:l}];if(n.endsWith('test_event')){if(fail)throw Error('db');return {handled:true}};return true},token:async()=>'fixture',timeout:()=>undefined,fetcher:async(u,x)=>{calls.push([u,x]);return u.endsWith(':polling')?{status:200,ok:true,json:async()=>[event]}:{status:200,ok:true}},enqueue:async()=>{throw Error('POS duplicate')},process:async()=>{},logger:{warn:()=>{}}});
test('Shipping persists and processes before immediate acknowledgment, without duplicate POS sale',async()=>{calls=[];await mock().poll();const names=calls.map(x=>x[0]);assert.ok(names.indexOf('pitacco_ifood_shipping_test_event')>=0&&names.indexOf('pitacco_ifood_shipping_test_event')<names.indexOf('https://merchant-api.ifood.com.br/events/v1.0/events/acknowledgment'));assert.equal(calls.at(-1)[1].p_acked,1);assert.equal(calls.at(-1)[1].p_ok,true)});
test('Shipping never acknowledges an event when persistence fails',async()=>{calls=[];await mock(true).poll();assert.equal(calls.some(x=>x[0].endsWith('/acknowledgment')),false);assert.equal(calls.at(-1)[1].p_ok,false)});

for(const done of [true,false])test('Order event acknowledgment requires durable completion: '+done,async()=>{
 const calls=[];const e={...event,salesChannel:'IFOOD',fullCode:'PLACED'};
 const p=createShippingTestPoller({rpc:async(n,b)=>{calls.push([n,b]);if(n.endsWith('claim_poll'))return [{merchant_id:m,lease:l}];if(n.endsWith('order_event_done'))return done;if(n.endsWith('test_event'))return {handled:false,test_merchant:true};return true},token:async()=>'fixture',timeout:()=>undefined,fetcher:async(u)=>{calls.push([u]);return u.endsWith(':polling')?{status:200,ok:true,json:async()=>[e]}:{status:200,ok:true}},enqueue:async()=>{calls.push(['duplicate']);return false},process:async()=>{calls.push(['processed'])},logger:{warn:()=>{}}});
 await p.poll();assert.ok(calls.some(x=>x[0]==='processed'));assert.equal(calls.some(x=>x[0].endsWith('/acknowledgment')),done);assert.equal(calls.at(-1)[1].p_ok,done);
});

test('POS address request is durably saved before acknowledgment without unrelated metadata',async()=>{
 const calls=[];const addressEvent={...event,fullCode:'DELIVERY_ADDRESS_CHANGE_REQUESTED',metadata:{address:{streetName:'Rua teste',city:'Cidade teste',coordinates:{latitude:-22,longitude:-43},secret:'never persist'},other:'never persist'}};
 const p=createShippingTestPoller({rpc:async(n,b)=>{calls.push([n,b]);if(n.endsWith('claim_poll'))return [{merchant_id:m,lease:l}];return {handled:true}},token:async()=>'fixture',timeout:()=>undefined,fetcher:async(u)=>{calls.push([u]);return u.endsWith(':polling')?{status:200,ok:true,json:async()=>[addressEvent]}:{status:200,ok:true}},enqueue:async()=>{throw Error('POS duplicate')},process:async()=>{},logger:{warn:()=>{}}});
 await p.poll();const i=calls.findIndex(x=>x[0].endsWith('address_event'));assert.ok(i>=0&&i<calls.findIndex(x=>x[0].endsWith('/acknowledgment')));assert.equal(calls[i][1].p_address.streetName,'Rua teste');assert.equal(calls[i][1].p_address.secret,undefined);
});

for(const [short,full] of [['DRGO','DELIVERY_RETURNING_TO_ORIGIN'],['DRDO','DELIVERY_RETURNED_TO_ORIGIN'],['DRCR','DELIVERY_RETURN_CODE_REQUESTED']])test('Shipping persists '+full+' without storing codes or duplicating a POS sale',async()=>{
 const calls=[],e={...event,fullCode:undefined,code:short,metadata:{returnCode:'fixture-secret'}};
 const p=createShippingTestPoller({rpc:async(n,b)=>{calls.push([n,b]);if(n.endsWith('claim_poll'))return [{merchant_id:m,lease:l}];return {handled:true}},token:async()=>'fixture',timeout:()=>undefined,fetcher:async(u)=>{calls.push([u]);return u.endsWith(':polling')?{status:200,ok:true,json:async()=>[e]}:{status:200,ok:true}},enqueue:async()=>{throw Error('POS duplicate')},process:async()=>{},logger:{warn:()=>{}}});
 await p.poll();const i=calls.findIndex(x=>x[0].endsWith('test_return_event'));assert.ok(i>=0&&i<calls.findIndex(x=>x[0].endsWith('/acknowledgment')));assert.equal(calls[i][1].p_code,full);assert.ok(!JSON.stringify(calls[i]).includes('fixture-secret'));
});
test('return event cannot be acknowledged if its ledger is unavailable',async()=>{
 const calls=[],e={...event,fullCode:'DELIVERY_RETURNED_TO_ORIGIN'};
 const p=createShippingTestPoller({rpc:async(n,b)=>{calls.push([n,b]);if(n.endsWith('claim_poll'))return [{merchant_id:m,lease:l}];if(n.endsWith('return_event'))throw Error('db');return true},token:async()=>'fixture',timeout:()=>undefined,fetcher:async(u)=>{calls.push([u]);return u.endsWith(':polling')?{status:200,ok:true,json:async()=>[e]}:{status:200,ok:true}},enqueue:async()=>{},process:async()=>{},logger:{warn:()=>{}}});
 await p.poll();assert.equal(calls.some(x=>x[0].endsWith('/acknowledgment')),false);
});

test('poll evidence identifies actual client and duplicate returned by durable ledger before ACK',async()=>{
 const calls=[],clientId='55555555-5555-4555-8555-555555555555';let processed=0;
 const p=createShippingTestPoller({clientId,rpc:async(n,b)=>{calls.push([n,b]);if(n.endsWith('claim_poll'))return [{merchant_id:m,lease:l}];if(n.endsWith('test_event'))return {handled:true,duplicate:processed++>0};return true},token:async()=>'fixture',timeout:()=>undefined,fetcher:async(u)=>{calls.push([u]);return u.endsWith(':polling')?{status:200,ok:true,json:async()=>[event,event]}:{status:202,ok:true}},enqueue:async()=>{throw Error('POS duplicate')},process:async()=>{},logger:{warn:()=>{}}});
 await p.poll();const [name,data]=calls.at(-1);assert.equal(name,'pitacco_ifood_shipping_test_finish_evidence');assert.equal(data.p_client,clientId);assert.ok(Number.isFinite(Date.parse(data.p_started)));assert.equal(data.p_acked,2);
 assert.deepEqual(data.p_attempts.map(a=>[a.event_id,a.duplicate,a.ack_http]),[[event.id,false,202],[event.id,true,202]]);
 for(const a of data.p_attempts){assert.ok(Date.parse(a.ack_at)>=Date.parse(a.processed_at));}
 assert.ok(!JSON.stringify(data).includes('fixture'));
});
test('failed evidence RPC falls back to original lease release',async()=>{
 const calls=[];
 const p=createShippingTestPoller({clientId:'55555555-5555-4555-8555-555555555555',rpc:async(n,b)=>{calls.push([n,b]);if(n.endsWith('claim_poll'))return [{merchant_id:m,lease:l}];if(n.endsWith('finish_evidence'))throw Error('migration missing');return true},token:async()=>'fixture',timeout:()=>undefined,fetcher:async()=>({status:204,ok:true}),enqueue:async()=>{},process:async()=>{},logger:{warn:()=>{}}});
 await p.poll();assert.equal(calls.at(-1)[0],'pitacco_ifood_shipping_test_finish_poll');assert.equal(calls.at(-1)[1].p_ok,true);
});

test('poll logs actual vault token application instead of legacy environment identity',async()=>{
 const calls=[],actual='55555555-5555-4555-8555-555555555555',legacy='66666666-6666-4666-8666-666666666666';
 const p=createShippingTestPoller({clientId:legacy,rpc:async(n,b)=>{calls.push([n,b]);if(n.endsWith('claim_poll'))return [{merchant_id:m,lease:l}];return true},token:async()=>({accessToken:'fixture',clientId:actual}),timeout:()=>undefined,fetcher:async(u,x)=>{assert.equal(x.headers.authorization,'Bearer fixture');return {status:204,ok:true}},enqueue:async()=>{},process:async()=>{},logger:{warn:()=>{}}});
 await p.poll();assert.equal(calls.at(-1)[1].p_client,actual);
});
