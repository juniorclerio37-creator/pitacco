import {test} from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
const read=path=>readFileSync(new URL('../revisions/0.12/'+path,import.meta.url),'utf8');
test('production staff session login is isolated from kitchen form layout',()=>{
 const gate=read('web/StaffSessionGate.jsx'),css=read('web/merchant-team.css');
 assert.ok(gate.includes('className="pitacco-auth-screen"'));
 assert.ok(gate.includes('className="pitacco-auth-form" onSubmit={login}'));
 assert.ok(css.includes('flex-direction:column!important'));
 assert.ok(gate.includes('client.auth.signInWithPassword'));
 assert.ok(gate.includes('if(surface===\'blocked-device\')'));
});
test('unified team does not grant merchant privileges to employee profiles',()=>{
 const ui=read('web/StaffAccessProfiles.jsx');
 assert.ok(ui.includes("kind==='management'"));
 assert.ok(ui.includes("client.rpc('add_store_member'"));
 assert.ok(ui.includes("rpc('pitacco_save_staff_access_proposal'"));
 assert.ok(ui.includes('normalizeStaffPermissions(draft.permissions)'));
 assert.ok(ui.includes('toggleStaffPermission(v.permissions'));
 assert.ok(ui.includes('issueStaffInvite(client,storeId,row)'));
 assert.ok(ui.includes('onMembersChanged'));
 assert.ok(read('restore.py').includes('members={members} currentUserId={session.user.id}'));
 assert.ok(!ui.includes('Autorizar acesso à loja'));
});
