import test from 'node:test';
import assert from 'node:assert/strict';
import {auditRelease309} from '../scripts/audit-release-309.mjs';
import {readFileSync} from 'node:fs';
const src=p=>readFileSync(new URL('../'+p,import.meta.url),'utf8');

test('PR 309 merge-readiness audit detects the current partial-deploy hazards',()=>{
 const report=auditRelease309({
  site:src('.github/workflows/site-deploy.yml'),
  admin:src('.github/workflows/admin-deploy.yml'),
  pedidos:src('.github/workflows/pedidos-apk.yml'),
  courier:src('.github/workflows/courier-apk.yml'),
  windows:src('.github/workflows/windows.yml'),
  approval:JSON.parse(src('pedidos/android-app/release-approval.json'))
 });
 assert.equal(report.readyForMerge,false);
 assert.equal(report.productionDeployed,false);
 for(const code of ['auto_site','auto_admin','auto_courier','windows_version_gate','physical_device_pending']){
  assert.ok(report.issues.some(issue=>issue.code===code),code);
 }
});
test('audit stays read-only and requires signing evidence',()=>{
 const report=auditRelease309({
  site:'on:\n  push:\n    branches: [main]',
  admin:'',pedidos:'',courier:'',windows:'',approval:{}
 });
 assert.equal(report.readyForMerge,false);
 assert.ok(report.issues.some(issue=>issue.code==='pedidos_approval'));
 assert.ok(report.issues.some(issue=>issue.code==='courier_signing_gate'));
});
