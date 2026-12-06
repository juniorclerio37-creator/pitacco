import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {spawnSync} from 'node:child_process';

const script=readFileSync(new URL('../scripts/smoke-customer-account-vps.sh',import.meta.url),'utf8');
test('positive VPS smoke is Bash-valid and rolls back all synthetic rows',()=>{
 const res=spawnSync('bash',['-n'],{input:script,encoding:'utf8'});
 assert.equal(res.status,0,res.stderr);
 assert.match(script,/BEGIN;/);
 assert.match(script,/SET LOCAL ROLE anon;/);
 assert.match(script,/ROLLBACK;/);
 assert.doesNotMatch(script,/\bCOMMIT;/);
 assert.match(script,/customer_password_accounts/);
 assert.match(script,/p_action=>'resume'/);
 assert.match(script,/p_action=>'logout'/);
 assert.match(script,/orders/);
});
