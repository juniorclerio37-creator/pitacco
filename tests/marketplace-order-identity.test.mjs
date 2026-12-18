import test from 'node:test';
import assert from 'node:assert/strict';
import {orderMarketplaceIdentity,marketplaceOrderName,marketplaceOrderOptions,filterMarketplaceOrders} from '../revisions/0.12/web/marketplaceOrderIdentity.mjs';
const row=(id,provider,name)=>({source:provider,receipt:{marketplace_connection_id:id,marketplace_identity:{connection_id:id,provider,name}}});
test('shared order board identifies source by immutable snapshot and filters without duplicating orders',()=>{
 const a=row('a','ifood','Marca A'),b=row('b','99food','Marca B'),legacy={source:'ifood',receipt:{}};
 assert.equal(marketplaceOrderName(a),'Marca A');
 assert.deepEqual(filterMarketplaceOrders([a,b,legacy],'a'),[a]);
 assert.deepEqual(filterMarketplaceOrders([a,b,legacy],'all'),[a,b,legacy]);
 assert.equal(marketplaceOrderOptions([a,a,b,legacy]).length,2);
 assert.equal(orderMarketplaceIdentity({...a,source:'99food'}),null);
 assert.equal(orderMarketplaceIdentity({...a,receipt:{...a.receipt,marketplace_connection_id:'other'}}),null);
});
