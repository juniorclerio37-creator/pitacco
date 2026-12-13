import test from 'node:test';
import assert from 'node:assert/strict';
import {native99FoodLogistics,native99FoodBadge,allowOwnAssignment,partnerStatusLabel,scopedPartnerSnapshots} from '../native99FoodLogistics.mjs';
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
