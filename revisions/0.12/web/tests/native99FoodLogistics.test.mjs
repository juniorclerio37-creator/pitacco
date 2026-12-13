import test from 'node:test';
import assert from 'node:assert/strict';
import {native99FoodLogistics,native99FoodBadge,allowOwnAssignment} from '../native99FoodLogistics.mjs';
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
