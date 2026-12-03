import {test} from 'node:test';import assert from 'node:assert/strict';
import {parseStaffRoute,applyStaffRoute,readStaffRoute} from '../revisions/0.12/web/staffSessionRouting.mjs';
const store='f4200000-0000-0000-0000-000000000001';
test('server route distinguishes manager, worker, and revoked worker',()=>{
 assert.deepEqual(parseStaffRoute({mode:'legacy'}),{mode:'legacy'});
 assert.deepEqual(parseStaffRoute({mode:'staff',workspaces:[]}),{mode:'staff',workspaces:[]});
 const staff=parseStaffRoute({mode:'staff',workspaces:[{store_id:store,store_name:'Cozinha',permissions:['orders.view','orders.prepare']}]});
 assert.equal(staff.workspaces.length,1);
 assert.throws(()=>applyStaffRoute(staff,{mode:'legacy'}),/inconsistente/);
 assert.deepEqual(applyStaffRoute(staff,{mode:'staff',workspaces:[]}),{mode:'staff',workspaces:[]});
});
test('invalid or unknown permission data never falls back',async()=>{
 assert.throws(()=>parseStaffRoute(null));
 assert.throws(()=>parseStaffRoute({mode:'legacy',workspaces:[]}));
 assert.throws(()=>parseStaffRoute({mode:'staff',workspaces:[{store_id:store,store_name:'Loja',permissions:['orders.view','unknown.permission']}]}));
 const client={rpc(name){assert.equal(name,'pitacco_staff_session_route');return {abortSignal:async()=>({error:Error('revoked')})}}};
 await assert.rejects(readStaffRoute(client,new AbortController().signal),/revoked/);
});

test('history permission is recognized without enabling financial or print actions',()=>{
 assert.equal(parseStaffRoute({mode:'staff',workspaces:[{store_id:store,store_name:'Atendimento',permissions:['orders.view','orders.history']}]}).workspaces.length,1);
 assert.throws(()=>parseStaffRoute({mode:'staff',workspaces:[{store_id:store,store_name:'Loja',permissions:['orders.history']}]}));
});

test('cancel capability is independent of prepare',()=>{assert.equal(parseStaffRoute({mode:'staff',workspaces:[{store_id:store,store_name:'Atendimento',permissions:['orders.view','orders.cancel']}]}).workspaces.length,1);assert.throws(()=>parseStaffRoute({mode:'staff',workspaces:[{store_id:store,store_name:'Loja',permissions:['orders.cancel']}]}));});

test('delivery-only account can enter its authorized workspace without orders access',()=>{
 const route=parseStaffRoute({mode:'staff',workspaces:[{store_id:store,store_name:'Expedição',permissions:['delivery.view']}]});
 assert.deepEqual(route.workspaces[0].permissions,['delivery.view']);
 assert.throws(()=>parseStaffRoute({mode:'staff',workspaces:[{store_id:store,store_name:'Loja',permissions:['delivery.view','orders.cancel']}]}));
});

test('independent read modules do not require orders access or grant writes',()=>{for(const p of ['catalog.view','inventory.view','customers.view','reports.view'])assert.deepEqual(parseStaffRoute({mode:'staff',workspaces:[{store_id:store,store_name:'Consultas',permissions:[p]}]}).workspaces[0].permissions,[p]);assert.throws(()=>parseStaffRoute({mode:'staff',workspaces:[{store_id:store,store_name:'Loja',permissions:['catalog.manage']}]}));});

test('finance and cash read-only workspaces are independent',()=>{for(const p of ['cash.view','finance.view'])assert.deepEqual(parseStaffRoute({mode:'staff',workspaces:[{store_id:store,store_name:'Consulta',permissions:[p]}]}).workspaces[0].permissions,[p]);assert.throws(()=>parseStaffRoute({mode:'staff',workspaces:[{store_id:store,store_name:'Caixa',permissions:['cash.manage']}]}));});

test('accept requires order visibility',()=>{assert.equal(parseStaffRoute({mode:'staff',workspaces:[{store_id:store,store_name:'Atendimento',permissions:['orders.view','orders.accept']}]}).workspaces.length,1);assert.throws(()=>parseStaffRoute({mode:'staff',workspaces:[{store_id:store,store_name:'Atendimento',permissions:['orders.accept']}]}));});

test('reprint depends on order visibility',()=>{assert.equal(parseStaffRoute({mode:'staff',workspaces:[{store_id:store,store_name:'Atendimento',permissions:['orders.view','orders.reprint']}]}).workspaces.length,1);assert.throws(()=>parseStaffRoute({mode:'staff',workspaces:[{store_id:store,store_name:'Atendimento',permissions:['orders.reprint']}]}));});

test('dispatch assignment and management are independently scoped',()=>{for(const p of ['delivery.assign','delivery.manage']){assert.equal(parseStaffRoute({mode:'staff',workspaces:[{store_id:store,store_name:'Expedição',permissions:['delivery.view',p]}]}).workspaces.length,1);assert.throws(()=>parseStaffRoute({mode:'staff',workspaces:[{store_id:store,store_name:'Loja',permissions:['catalog.view',p]}]}));}});

test('customer notes and loyalty have restricted routing',()=>{assert.equal(parseStaffRoute({mode:'staff',workspaces:[{store_id:store,store_name:'Loja',permissions:['customers.view','customers.manage']}]}).workspaces.length,1);assert.throws(()=>parseStaffRoute({mode:'staff',workspaces:[{store_id:store,store_name:'Loja',permissions:['customers.manage']}]}));assert.equal(parseStaffRoute({mode:'staff',workspaces:[{store_id:store,store_name:'Loja',permissions:['loyalty.manage']}]}).workspaces.length,1);});

test('integration and supervisor workspaces are independent',()=>{for(const p of ['integrations.manage','staff.manage'])assert.equal(parseStaffRoute({mode:'staff',workspaces:[{store_id:store,store_name:'Loja',permissions:[p]}]}).workspaces.length,1);});

test('creation-only route never requires or grants order list permission',()=>{const route=parseStaffRoute({mode:'staff',workspaces:[{store_id:store,store_name:'Garçom',permissions:['orders.create']}]});assert.deepEqual(route.workspaces[0].permissions,['orders.create']);for(const p of ['orders.accept','orders.prepare','orders.history','orders.cancel','orders.reprint'])assert.throws(()=>parseStaffRoute({mode:'staff',workspaces:[{store_id:store,store_name:'Garçom',permissions:['orders.create',p]}]}));});
