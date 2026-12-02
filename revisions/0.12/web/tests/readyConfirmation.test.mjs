import test from 'node:test';
import assert from 'node:assert/strict';
import {readyItems,readyCount,readyFingerprint} from '../readyConfirmation.mjs';
test('counts units not product rows or complements',()=>{
 const order={receipt:{items:[{name:'Açaí Supremo',quantity:2,modifiers:[{name:'Nutella',quantity:3}]},{name:'Açaí 300ml',quantity:1}]}};
 const rows=readyItems(order);assert.equal(rows.length,2);assert.equal(readyCount(rows),3);
});
test('missing quantities do not invent counts',()=>{
 assert.equal(readyCount(readyItems({receipt:{items:[{name:'Item'}]}})),null);
 assert.equal(readyCount([]),null);
});
test('changes to quantities and modifiers require new confirmation',()=>{
 const a={receipt:{items:[{name:'Açaí',quantity:2,modifiers:['Banana']}]}};
 const b={receipt:{items:[{name:'Açaí',quantity:2,modifiers:['Morango']}]}};
 assert.notEqual(readyFingerprint(a),readyFingerprint(b));
});
