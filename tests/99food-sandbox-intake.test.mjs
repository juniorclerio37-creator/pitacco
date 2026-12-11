import test from 'node:test';
import assert from 'node:assert/strict';
import {processSandboxNewOrder as run} from '../supabase/functions/_shared/99food-sandbox-intake.mjs';
const orderId='5764708296451753449',scope={environment:'sandbox',storeId:'11111111-1111-4111-8111-111111111111',appId:'5764607563784521776',shopId:'5764620088700830453',appShopId:'10001',revision:3};
const event={event_type:'orderNew',disposition:'quarantined',store_id:scope.storeId,app_id:scope.appId,app_shop_id:scope.appShopId,revision:3,id:'11',digest:'a'.repeat(64),event_timestamp:1000};
const receipt={is_test:true,test:true,source:'99food',external_order_id:orderId,display_number:'5',logistics:'loja',items:[{name:'CI',quantity:1,unit_price:185,modifiers:[]}],subtotal:185,discount:0,total:192.99,delivery_fee_customer:1,provider_service_fee:6.99,payment:'CASH',payment_status:'pending',collect_on_delivery:true,amount_to_collect:192.99,provider_payment_review:false,change_for:200};
const verified={operational_write_allowed:false,blockers:['operational_admission_unverified','financial_gross_and_fee_contract_unverified'],receipt,customer_total_cents:19299,commission_base_cents:18500,delivery_fee_customer_cents:100,service_fee_cents:699,merchant_net_cents:null};
const detail=status=>({errno:0,data:{is_test:1,order_id:orderId,shop:{shop_id:scope.shopId,app_shop_id:scope.appShopId},status,delivery_type:2,fulfillment_mode:0,pay_method:2,pay_channel:153,order_items:[]}});
function fixture(over={}){
 let count=0;const admissions=[];
 const deps={enabled:true,now:()=>1010,decryptEvent:async()=>({order_id:orderId}),findExisting:async()=>'none',detail:async()=>{count++;return detail(100)},buildImportPreviewV3:()=>({}),receiptAdapter:()=>({}),validateValues:()=>verified,admit:async input=>{admissions.push(input);return{status:'admitted'}},...over};
 return {deps,admissions,reads:()=>count};
}
const req={pilotScope:scope,event};
test('admit only fresh official new sandbox order via deterministic request ID and verified values',async()=>{const x=fixture();assert.deepEqual(await run(req,x.deps),{status:'admitted'});assert.equal(x.reads(),2);const a=x.admissions[0];assert.equal(a.eventId,'11');assert.equal(a.order.status,'pending');assert.equal(a.order.receipt.provider_admission_origin,'authenticated_webhook');assert.equal(a.order.receipt.provider_status,100);assert.equal(a.order.gross,192.99);assert.equal(a.commissionBaseCents,18500);});
test('duplicate replay never sends detail or writes another order',async()=>{const x=fixture({findExisting:async()=>'matching'});assert.equal((await run(req,x.deps)).status,'duplicate');assert.equal(x.reads(),0);assert.equal(x.admissions.length,0);});
test('old events and other stores cannot be admitted',async()=>{const x=fixture();assert.equal((await run({...req,event:{...event,event_timestamp:600}},x.deps)).status,'expired');await assert.rejects(run({...req,event:{...event,store_id:'other'}},x.deps),/event_scope_mismatch/);assert.equal(x.admissions.length,0);});
test('provider cancelled before local admission cannot be inserted',async()=>{let i=0;const x=fixture({detail:async()=>detail(i++?922:100)});assert.equal((await run(req,x.deps)).status,'terminal');assert.equal(x.admissions.length,0);});
test('unknown financial blockers require review',async()=>{const x=fixture({validateValues:()=>({...verified,blockers:['unknown_money']})});assert.equal((await run(req,x.deps)).status,'review');assert.equal(x.admissions.length,0);});
test('inconsistent event IDs and non-test official response are denied',async()=>{const x=fixture({decryptEvent:async()=>({order_id:orderId,order_info:{order_id:'1'}})});await assert.rejects(run(req,x.deps),/event_order_conflict/);const y=fixture({detail:async()=>{const d=detail(100);d.data.is_test=0;return d}});await assert.rejects(run(req,y.deps),/provider_test_marker_required/);assert.equal(y.admissions.length,0);});
