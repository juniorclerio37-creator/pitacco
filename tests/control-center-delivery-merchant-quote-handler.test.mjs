import {test} from 'node:test';
import assert from 'node:assert/strict';
import {createMerchantQuoteHandler} from '../supabase/functions/integration-delivery-merchant-quote/handler.mjs';
const id=n=>'cc100000-0000-0000-0000-'+String(n).padStart(12,'0');
const input={store_id:id(1),order_id:id(2)},auth={available:true,storeId:id(1),orderId:id(2),actorId:id(3),sessionId:id(4)};
const request=(body=input,headers={authorization:'Bearer fixture'})=>new Request('https://fixture.invalid/quote',{method:'POST',headers,body:JSON.stringify(body)});
test('only authorized live merchant scope reaches the quote runner; response never exposes quote data',async()=>{
 let calls=0;
 const handler=createMerchantQuoteHandler({enabled:true,authorize:async(p,token)=>{assert.deepEqual(p,{p_store:id(1),p_order:id(2)});assert.equal(token,'Bearer fixture');return auth},run:async(p)=>{calls++;assert.deepEqual(p,{storeId:id(1),orderId:id(2),actorId:id(3),sessionId:id(4)});return {quotes:[{secret:'PRIVATE'}]}}});
 const r=await handler(request());assert.equal(r.status,200);assert.deepEqual(await r.json(),{state:'updated'});assert.equal(calls,1);
 assert.equal((await handler(request({...input,actorId:id(3)}))).status,400);
 assert.equal((await handler(request(input,{}))).status,401);
 assert.equal((await handler(request(input,{authorization:'Bearer fixture',origin:'https://evil.invalid'}))).status,403);
 assert.equal(calls,1);
});
test('disabled, unavailable, invalid scope and unauthorized requests never reach providers',async()=>{
 for(const [enabled,authorize,status] of [[false,async()=>auth,503],[true,async()=>({available:false}),200],[true,async()=>({...auth,orderId:id(9)}),403],[true,async()=>{throw Error('denied')},403]]){
  let calls=0;const handler=createMerchantQuoteHandler({enabled,authorize,run:async()=>{calls++;return {quotes:[]}}});
  assert.equal((await handler(request())).status,status);assert.equal(calls,0);
 }
});
test('rate limit and unconfirmed outcomes are redacted, no retries',async()=>{
 for(const [error,status,state] of [['quote_rate_limited',429,'rate_limited'],['PRIVATE',503,'unconfirmed']]){
  let calls=0;const h=createMerchantQuoteHandler({enabled:true,authorize:async()=>auth,run:async()=>{calls++;throw Error(error)}});
  const r=await h(request());assert.equal(r.status,status);assert.deepEqual(await r.json(),{state});assert.equal(calls,1);
 }
});

test('own fleet priority does not call a partner or expose any personal courier data',async()=>{
 let calls=0;const handler=createMerchantQuoteHandler({enabled:true,authorize:async()=>({available:false,reason:'own_priority',private:'PRIVATE'}),run:async()=>{calls++;return {quotes:[]}}});
 const r=await handler(request());assert.equal(r.status,200);assert.deepEqual(await r.json(),{state:'own_priority'});assert.equal(calls,0);
});
