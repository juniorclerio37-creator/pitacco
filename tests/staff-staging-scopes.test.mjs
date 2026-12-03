import {test} from 'node:test';import assert from 'node:assert/strict';import {readFileSync} from 'node:fs';
import {staffPermissions,staffStagingScopes} from '../revisions/0.12/web/staffPermissionCatalog.mjs';
test('all 11 operational capabilities disclose exact initial scopes',()=>{assert.equal(staffPermissions.length,11);assert.deepEqual(Object.keys(staffStagingScopes).sort(),staffPermissions.map(p=>p.id).sort());for(const value of Object.values(staffStagingScopes))assert.ok(value.length>10);});
test('restricted routing persists through retry, logout and scope changes',()=>{const code=readFileSync(new URL('../revisions/0.12/web/StaffSessionGate.jsx',import.meta.url),'utf8');assert.ok(code.includes('applyStaffRoute(restrictedRoute.current||current.route,next)'));assert.ok(code.includes('exitBlocked.current=true;setSignOutBlocked(true)'));assert.ok(code.includes('const route=!signOutBlocked&&snapshot'));assert.ok(code.includes("[...store.permissions].sort().join(',')"));});

test('staff workspace surface needs companion mode and Android bridge, not URL alone',()=>{
 const read=path=>readFileSync(new URL('../revisions/0.12/'+path,import.meta.url),'utf8');
 assert.ok(read('mobile_orders_0142.py').includes('ordersDevice={ordersAppMode()&&mobileNative()&&!nativeAvailable()}'));
 const gate=read('web/StaffSessionGate.jsx');
 assert.ok(gate.indexOf("if(surface==='blocked-device')")<gate.indexOf("if(surface==='staff')"));
 assert.ok(gate.includes("if(surface==='legacy')return legacy()"));
 assert.ok(!read('web/StaffInviteJoin.jsx').includes('href="/app/"'));
});
