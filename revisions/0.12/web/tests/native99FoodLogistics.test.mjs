import test from 'node:test';
import assert from 'node:assert/strict';
import {native99FoodLogistics,native99FoodBadge,allowOwnAssignment,partnerStatusLabel,scopedPartnerSnapshots,native99FoodBoardStage,native99FoodRider,canMarkOrderReady,fetchProduction99Capabilities} from '../native99FoodLogistics.mjs';
const order=logistics=>({source:'99food',receipt:{environment:'production',provider_sandbox:false,is_test:false,test:false,logistics}});
test('native partner stays partner even with conflicting own delivery row',()=>{
 const o=order('marketplace');
 assert.equal(native99FoodLogistics(o),'marketplace');
 assert.deepEqual(native99FoodBadge(o),{type:'partner',label:'Entrega via 99Food'});
 assert.equal(allowOwnAssignment(o,{logistics_provider:'loja'}),false);
});
test('own delivery remains assignable and pickup never is',()=>{
 assert.equal(allowOwnAssignment(order('loja'),{logistics_provider:'loja'}),true);
 assert.equal(allowOwnAssignment(order('loja'),{logistics_provider:'marketplace'}),false);
 assert.equal(allowOwnAssignment(order('retirada'),{logistics_provider:'loja'}),false);
 assert.equal(allowOwnAssignment(order(undefined),{logistics_provider:'loja'}),false);
});
test('other integrations and sandbox preserve existing assignment behavior',()=>{
 assert.equal(allowOwnAssignment({source:'ifood'},{logistics_provider:'loja'}),true);
 assert.equal(allowOwnAssignment({source:'99food',receipt:{environment:'sandbox',is_test:true}},{logistics_provider:'loja'}),true);
});

test('partner label requires exact native order and official terminal proof',()=>{
 const o={...order('marketplace'),id:'one'};
 const snapshot={order_id:'one',state:'checking',provider_order_status:400};
 assert.equal(partnerStatusLabel(o,snapshot),'99Food verificando a entrega');
 assert.equal(partnerStatusLabel(o,{...snapshot,state:'delivered'}),null);
 assert.equal(partnerStatusLabel(o,{...snapshot,state:'delivered',provider_order_status:600}),'Entrega confirmada pela 99Food');
 assert.equal(partnerStatusLabel(o,{...snapshot,order_id:'other'}),null);
 assert.equal(partnerStatusLabel({...order('loja'),id:'one'},snapshot),null);
 assert.equal(partnerStatusLabel(o,{...snapshot,state:'in_delivery',provider_order_status:921}),null);
});
test('partner result is limited to requested IDs and duplicate conflicts fail closed',()=>{
 const a={order_id:'a',state:'checking'},b={order_id:'b',state:'attention'};
 assert.deepEqual({...scopedPartnerSnapshots([a,b,{order_id:'other'}],['a'])},{a});
 assert.deepEqual({...scopedPartnerSnapshots([a,{...a,state:'delivered'},b],['a','b'])},{b});
 assert.deepEqual({...scopedPartnerSnapshots(null,['a'])},{});
});

test('native delivery advances only on confirmed physical pickup and preserves terminal stages',()=>{
 const o={...order('marketplace'),id:'real-order',status:'accepted'};
 const snap=(state,delivery,status=400)=>({order_id:o.id,state,provider_delivery_status:delivery,provider_order_status:status});
 assert.equal(native99FoodBoardStage(o,'ready',snap('courier_on_way',120)),'ready');
 assert.equal(native99FoodBoardStage(o,'ready',snap('courier_arrived',130)),'ready');
 assert.equal(native99FoodBoardStage(o,'ready',snap('in_delivery',140)),'delivery');
 assert.equal(native99FoodBoardStage(o,'preparing',snap('in_delivery',140)),'delivery');
 assert.equal(native99FoodBoardStage(o,'ready',snap('customer_arrived',150,500)),'delivery');
 assert.equal(native99FoodBoardStage(o,'ready',snap('checking',160,500)),'delivery');
 assert.equal(native99FoodBoardStage(o,'ready',snap('in_delivery',130)),'ready');
 assert.equal(native99FoodBoardStage(o,'ready',snap('in_delivery',140,921)),'ready');
 assert.equal(native99FoodBoardStage(o,'delivery',snap('delivered',160,600)),'completed');
 assert.equal(native99FoodBoardStage(o,'delivery',snap('delivered',160,400)),'delivery');
 for(const terminal of ['completed','cancelled','rejected'])
  assert.equal(native99FoodBoardStage(o,terminal,snap('in_delivery',140)),terminal);
 assert.equal(native99FoodBoardStage(o,'ready',{...snap('in_delivery',140),order_id:'another'}),'ready');
 assert.equal(native99FoodBoardStage({...o,receipt:{...o.receipt,logistics:'loja'}},'ready',snap('in_delivery',140)),'ready');
 assert.equal(native99FoodBoardStage({...o,receipt:{...o.receipt,is_test:true}},'ready',snap('in_delivery',140)),'ready');
 assert.equal(native99FoodBoardStage({...o,source:'ifood'},'ready',snap('in_delivery',140)),'ready');
 assert.equal(native99FoodBoardStage({...o,status:'pending'},'analysis',snap('in_delivery',140)),'analysis');
 assert.equal(native99FoodBoardStage(o,'ready',null),'ready');
});

test('active 99Food rider is visible only for the same native active order',()=>{
 const o={...order('marketplace'),id:'one',status:'accepted'};
 const s={order_id:'one',state:'in_delivery',provider_order_status:400,rider_name:'Test Rider',rider_phone:'+5511999999999'};
 assert.deepEqual(native99FoodRider(o,s),{name:'Test Rider',phone:'+5511999999999'});
 assert.equal(native99FoodRider(o,{...s,order_id:'other'}),null);
 assert.equal(native99FoodRider(o,{...s,state:'reassigning'}),null);
 assert.equal(native99FoodRider(o,{...s,state:'delivered',provider_order_status:600}),null);
 assert.equal(native99FoodRider({...o,preparation_status:'completed'},s),null);
 assert.equal(native99FoodRider({...o,receipt:{...o.receipt,logistics:'loja'}},s),null);
 assert.deepEqual(native99FoodRider(o,{...s,rider_phone:'javascript:bad'}),{name:'Test Rider',phone:''});
});


test('preparation actions are restricted to preparing stage',()=>{
 const o={...order('marketplace'),id:'today-542033',status:'accepted',preparation_status:'preparing'};
 o.receipt.provider_status=200;
 const snapshot={order_id:o.id,state:'in_delivery',provider_delivery_status:140,provider_order_status:200};
 const stage=native99FoodBoardStage(o,'preparing',snapshot);
 assert.equal(stage,'delivery');
 assert.equal(canMarkOrderReady(o,stage,true),false);
 assert.equal(canMarkOrderReady(o,'preparing',true),true);
 assert.equal(canMarkOrderReady(o,'preparing',false),false);
 for(const terminalStage of ['ready','dispatched','delivery','completed','cancelled']) assert.equal(canMarkOrderReady(o,terminalStage,true),false);
 assert.equal(canMarkOrderReady(o,stage,false),false);
 assert.equal(canMarkOrderReady({...o,preparation_status:'ready'},stage,true),false);
 assert.equal(canMarkOrderReady({...o,receipt:{...o.receipt,provider_status:600}},stage,true),false);
 assert.equal(canMarkOrderReady(o,'completed',true),false);
 assert.equal(canMarkOrderReady({...o,receipt:{...o.receipt,logistics:'loja'}},stage,true),false);
 assert.equal(canMarkOrderReady({...o,receipt:{...o.receipt,logistics:'loja'}},'preparing',true),true);
 assert.equal(canMarkOrderReady({...o,source:'ifood'},stage,true),false);
 assert.equal(canMarkOrderReady({...o,source:'ifood'},'preparing',false),true);
});
test('capability lookup covers all 140 orders in authorized batches, rejects foreign IDs',async()=>{
 const ids=Array.from({length:140},(_,i)=>`order-${i}`),batches=[];
 const client={rpc:async(name,args)=>{assert.equal(name,'pitacco_99food_production_capabilities');assert.equal(args.p_store,'store');batches.push(args.p_orders);return {data:[...args.p_orders,'other-store']}}};
 assert.deepEqual(await fetchProduction99Capabilities(client,'store',ids),ids);
 assert.deepEqual(batches.map(b=>b.length),[100,40]);
 const failed={rpc:async(_name,args)=>args.p_orders.length===100?{error:new Error('unavailable')}:{data:args.p_orders}};
 assert.deepEqual(await fetchProduction99Capabilities(failed,'store',ids),ids.slice(100));
});
