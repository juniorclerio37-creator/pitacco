import test from 'node:test';
import assert from 'node:assert/strict';
import {processSandboxCancellation as run} from '../supabase/functions/_shared/99food-sandbox-cancellation.mjs';
import {sandboxRequestId} from '../supabase/functions/_shared/99food-sandbox-admission-plan.mjs';
const orderId='5764708296451753449',scope={environment:'sandbox',storeId:'11111111-1111-4111-8111-111111111111',appId:'5764607563784521776',shopId:'5764620088700830453',appShopId:'10001',revision:3};
const event={event_type:'orderCancel',disposition:'quarantined',store_id:scope.storeId,app_id:scope.appId,app_shop_id:scope.appShopId,revision:3,id:'11',digest:'a'.repeat(64),event_timestamp:1000};
const local={id:'22222222-2222-4222-8222-222222222222',store_id:scope.storeId,source:'99food',request_id:sandboxRequestId({...scope,orderId}),status:'accepted',preparation_status:'ready',receipt:{is_test:true,test:true,provider_sandbox:true,environment:'sandbox',external_order_id:orderId,logistics:'loja',provider_status:400}};
const detail=status=>({errno:0,data:{is_test:1,order_id:orderId,shop:{shop_id:scope.shopId,app_shop_id:scope.appShopId},status,delivery_type:2,fulfillment_mode:0,pay_method:2,pay_channel:153,order_items:[]}});
function fixture(over={}){
 const writes=[];
 return {writes,deps:{enabled:true,now:()=>1100,decryptEvent:async()=>({order_id:orderId}),loadLocal:async()=>local,detail:async()=>detail(922),commitCancellation:async input=>{writes.push(input);return{status:'cancelled'}},...over}};
}
const req={pilotScope:scope,event};
test('authenticated cancellation requires fresh terminal provider state before commit',async()=>{const x=fixture();assert.deepEqual(await run(req,x.deps),{status:'cancelled'});assert.equal(x.writes[0].providerStatus,922);assert.equal(x.writes[0].expectedStatus,400);assert.equal(x.writes[0].eventId,'11')});
test('active official order or conflicting completion never cancels',async()=>{for(const status of [400,500,600]){const x=fixture({detail:async()=>detail(status)});assert.equal((await run(req,x.deps)).status,'review');assert.equal(x.writes.length,0)}});
test('completed local order never regresses',async()=>{const x=fixture({loadLocal:async()=>({...local,preparation_status:'completed',receipt:{...local.receipt,provider_status:600}})});assert.equal((await run(req,x.deps)).status,'review');assert.equal(x.writes.length,0)});
test('replayed confirmed cancellation is idempotent',async()=>{const x=fixture({loadLocal:async()=>({...local,status:'cancelled',receipt:{...local.receipt,provider_status:922}})});assert.equal((await run(req,x.deps)).status,'duplicate');assert.equal(x.writes.length,0)});
test('wrong shop, non-test provider or conflicting event ID never commits',async()=>{for(const over of [{decryptEvent:async()=>({order_id:orderId,order_info:{order_id:'1'}})},{detail:async()=>{const d=detail(922);d.data.is_test=0;return d}},{detail:async()=>{const d=detail(922);d.data.shop.shop_id='1';return d}}]){const x=fixture(over);await assert.rejects(run(req,x.deps));assert.equal(x.writes.length,0)}});
