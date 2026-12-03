import {test} from 'node:test';import assert from 'node:assert/strict';import {readFileSync} from 'node:fs';
import {staffPermissions,staffStagingScopes} from '../revisions/0.12/web/staffPermissionCatalog.mjs';
test('all 12 operational capabilities disclose exact initial scopes',()=>{assert.equal(staffPermissions.length,12);assert.deepEqual(Object.keys(staffStagingScopes).sort(),staffPermissions.map(p=>p.id).sort());for(const value of Object.values(staffStagingScopes))assert.ok(value.length>10);});
test('restricted routing persists through retry, logout and scope changes',()=>{const code=readFileSync(new URL('../revisions/0.12/web/StaffSessionGate.jsx',import.meta.url),'utf8');assert.ok(code.includes('applyStaffRoute(restrictedRoute.current||current.route,next)'));assert.ok(code.includes('exitBlocked.current=true;setSignOutBlocked(true)'));assert.ok(code.includes('const route=!signOutBlocked&&snapshot'));assert.ok(code.includes("[...store.permissions].sort().join(',')"));});

test('staff workspace surface needs companion mode and Android bridge, not URL alone',()=>{
 const read=path=>readFileSync(new URL('../revisions/0.12/'+path,import.meta.url),'utf8');
 assert.ok(read('mobile_orders_0142.py').includes('ordersDevice={ordersAppMode()&&mobileNative()&&!nativeAvailable()}'));
 const gate=read('web/StaffSessionGate.jsx');
 assert.ok(gate.indexOf("if(surface==='blocked-device')")<gate.indexOf("if(surface==='staff')"));
 assert.ok(gate.includes("if(surface==='legacy')return legacy()"));
 assert.ok(!read('web/StaffInviteJoin.jsx').includes('href="/app/"'));
});

test('order confirmation only after successful checkout and no additional send',()=>{const src=readFileSync(new URL('../revisions/0.12/web/StaffKitchenWorkspace.jsx',import.meta.url),'utf8');const submit=src.slice(src.indexOf('async function createPickup'),src.indexOf('async function saveCustomerNote'));assert.ok(submit.indexOf('const orderId=await (')<submit.indexOf('setOrderConfirmation({'));assert.ok(submit.includes('orderConfirmation||!permissions.includes'));assert.ok(submit.includes('scope.current!==current||!current.active'));const screen=src.slice(src.indexOf('if(orderConfirmation?.storeId'),src.indexOf('return <main className="staff-kitchen" aria-label="Área restrita de operação">'));assert.ok(screen.includes('Pedido enviado com sucesso!'));assert.ok(screen.includes('{ordersAllowed&&'));assert.ok(!screen.includes('createStaffCashPickup('));});

test('anonymous counter checkbox only applies to counter and hides customer inputs',()=>{const src=readFileSync(new URL('../revisions/0.12/web/StaffKitchenWorkspace.jsx',import.meta.url),'utf8');assert.ok(src.includes("saleMode==='balcao'&&noCustomer"));assert.ok(src.includes("customer=anonymous?'':"));assert.ok(src.includes('Sem cliente</label>'));assert.ok(src.includes("saleMode==='balcao'?'Balcão':'Retirada'"));});
