import {test} from 'node:test';import assert from 'node:assert/strict';
import {normalizeStaffCode,canInviteStaff,claimStaffInvite,issueStaffInvite,staffJoinPath} from '../revisions/0.12/web/staffInviteClient.mjs';
const code='ab'.repeat(24),row={id:'proposal',revision:2,status:'pending',permissions:['orders.view','orders.prepare']};
test('only supported permission sets can issue invitations',async()=>{
 assert.equal(canInviteStaff(row),true);assert.equal(canInviteStaff({...row,permissions:['orders.view','unknown.permission']}),false);
 assert.equal(canInviteStaff({...row,status:'cancelled'}),false);
 const calls=[];const client={rpc:async(name,args)=>{calls.push([name,args]);return {data:{code,expires_at:'2026-12-05T00:00:00Z'}}}};
 assert.equal((await issueStaffInvite(client,'store',row)).code,code);
 await assert.rejects(issueStaffInvite(client,'store',{...row,permissions:['unknown.permission']}),/disponíveis/);
 assert.equal(calls.length,1);assert.equal(calls[0][1].p_revision,2);
});
test('claim sends code only in authenticated RPC body',async()=>{
 assert.equal(normalizeStaffCode(' '+code.toUpperCase()+' '),code);
 assert.throws(()=>normalizeStaffCode('invalid'));
 assert.equal(staffJoinPath,'/app/?pitacco_staff_join=1');
 const client={rpc:async(name,args)=>{assert.equal(name,'pitacco_claim_staff_invite');assert.deepEqual(args,{p_code:code});return {data:{status:'claimed'}}}};
 assert.equal((await claimStaffInvite(client,code)).status,'claimed');
 await assert.rejects(claimStaffInvite({rpc:async()=>({error:Error('denied')})},code),/resgatar/);
});

test('history can be invited independently of preparation',()=>{
 assert.equal(canInviteStaff({...row,permissions:['orders.view','orders.history']}),true);
 assert.equal(canInviteStaff({...row,permissions:['orders.history']}),false);
 assert.equal(canInviteStaff({...row,permissions:['orders.view','orders.history','unknown.permission']}),false);
});

test('cancel permission can be invited without granting accept or print',()=>{assert.equal(canInviteStaff({...row,permissions:['orders.view','orders.cancel']}),true);assert.equal(canInviteStaff({...row,permissions:['orders.view','orders.cancel','unknown.permission']}),false);});

test('delivery-only invitations are allowed, not assignment or order mutations',()=>{
 assert.equal(canInviteStaff({...row,permissions:['delivery.view']}),true);
 assert.equal(canInviteStaff({...row,permissions:['delivery.view','delivery.assign']}),true);assert.equal(canInviteStaff({...row,permissions:['delivery.assign']}),false);
 assert.equal(canInviteStaff({...row,permissions:['delivery.view','orders.cancel']}),false);
});



test('accept permission does not enable creation or reprint',()=>{assert.equal(canInviteStaff({...row,permissions:['orders.view','orders.accept']}),true);assert.equal(canInviteStaff({...row,permissions:['orders.accept']}),false);assert.equal(canInviteStaff({...row,permissions:['orders.view','orders.accept','unknown.permission']}),false);});

test('reprint does not enable order creation or device configuration',()=>{assert.equal(canInviteStaff({...row,permissions:['orders.view','orders.reprint']}),true);assert.equal(canInviteStaff({...row,permissions:['orders.reprint']}),false);assert.equal(canInviteStaff({...row,permissions:['orders.view','orders.reprint','unknown.permission']}),false);});

test('dispatch actions require delivery view and do not grant courier administration',()=>{assert.equal(canInviteStaff({...row,permissions:['delivery.view','delivery.manage']}),true);assert.equal(canInviteStaff({...row,permissions:['delivery.manage']}),false);assert.equal(canInviteStaff({...row,permissions:['delivery.view','unknown.permission']}),false);});






test('only operational profiles may receive invitations',()=>{assert.equal(canInviteStaff({...row,permissions:['orders.create']}),true);assert.equal(canInviteStaff({...row,permissions:['cash.manage']}),true);for(const p of ['cash.view','finance.view','finance.manage','reports.view','catalog.view','catalog.manage','inventory.view','inventory.manage','customers.view','customers.manage','loyalty.manage','couriers.manage','store.settings','integrations.manage','staff.manage']){assert.equal(canInviteStaff({...row,permissions:[p]}),false);assert.equal(canInviteStaff({...row,permissions:['orders.create',p]}),false);}});
