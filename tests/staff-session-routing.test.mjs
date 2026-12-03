import {test} from 'node:test';import assert from 'node:assert/strict';
import {parseStaffRoute,applyStaffRoute,readStaffRoute,staffRouteSurface} from '../revisions/0.12/web/staffSessionRouting.mjs';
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



test('accept requires order visibility',()=>{assert.equal(parseStaffRoute({mode:'staff',workspaces:[{store_id:store,store_name:'Atendimento',permissions:['orders.view','orders.accept']}]}).workspaces.length,1);assert.throws(()=>parseStaffRoute({mode:'staff',workspaces:[{store_id:store,store_name:'Atendimento',permissions:['orders.accept']}]}));});

test('reprint depends on order visibility',()=>{assert.equal(parseStaffRoute({mode:'staff',workspaces:[{store_id:store,store_name:'Atendimento',permissions:['orders.view','orders.reprint']}]}).workspaces.length,1);assert.throws(()=>parseStaffRoute({mode:'staff',workspaces:[{store_id:store,store_name:'Atendimento',permissions:['orders.reprint']}]}));});

test('dispatch assignment and management are independently scoped',()=>{for(const p of ['delivery.assign','delivery.manage']){assert.equal(parseStaffRoute({mode:'staff',workspaces:[{store_id:store,store_name:'Expedição',permissions:['delivery.view',p]}]}).workspaces.length,1);assert.throws(()=>parseStaffRoute({mode:'staff',workspaces:[{store_id:store,store_name:'Loja',permissions:['catalog.view',p]}]}));}});



test('creation-only route never requires or grants order list permission',()=>{const route=parseStaffRoute({mode:'staff',workspaces:[{store_id:store,store_name:'Garçom',permissions:['orders.create']}]});assert.deepEqual(route.workspaces[0].permissions,['orders.create']);for(const p of ['orders.accept','orders.prepare','orders.history','orders.cancel','orders.reprint'])assert.throws(()=>parseStaffRoute({mode:'staff',workspaces:[{store_id:store,store_name:'Garçom',permissions:['orders.create',p]}]}));});

test('administrative or legacy mixed profiles fail closed, cash receipts are independent',()=>{for(const p of ['cash.view','finance.view','finance.manage','reports.view','catalog.view','catalog.manage','inventory.view','inventory.manage','customers.view','customers.manage','loyalty.manage','couriers.manage','store.settings','integrations.manage','staff.manage'])assert.throws(()=>parseStaffRoute({mode:'staff',workspaces:[{store_id:store,store_name:'Loja',permissions:['orders.create',p]}]}));assert.deepEqual(parseStaffRoute({mode:'staff',workspaces:[{store_id:store,store_name:'Caixa',permissions:['cash.manage']}]}).workspaces[0].permissions,['cash.manage']);});

test('restricted employee never mounts a merchant workspace outside installed Android orders surface',()=>{
 const route=parseStaffRoute({mode:'staff',workspaces:[{store_id:store,store_name:'Atendimento',permissions:['orders.create']}]});
 assert.equal(staffRouteSurface(route,false),'blocked-device');
 assert.equal(staffRouteSurface(route,undefined),'blocked-device');
 assert.equal(staffRouteSurface(route,'true'),'blocked-device');
 assert.equal(staffRouteSurface(route,true),'staff');
 assert.equal(staffRouteSurface({mode:'staff',workspaces:[]},false),'blocked-device');
 assert.equal(staffRouteSurface({mode:'legacy'},false),'legacy');
 assert.equal(staffRouteSurface({mode:'legacy'},true),'legacy');
 assert.equal(staffRouteSurface(null,true),'pending');
});

test('waiter is exclusive and cannot combine with delivery or broad creation',()=>{const w=permissions=>({mode:'staff',workspaces:[{store_id:store,store_name:'Loja',permissions}]});assert.deepEqual(parseStaffRoute(w(['orders.waiter'])).workspaces[0].permissions,['orders.waiter']);for(const p of ['orders.create','orders.view','delivery.view','cash.manage'])assert.throws(()=>parseStaffRoute(w(['orders.waiter',p])));});
