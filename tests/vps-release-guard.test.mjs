import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {spawnSync} from 'node:child_process';
const script=readFileSync(new URL('../scripts/deploy-own-delivery-customer-login-vps.sh',import.meta.url),'utf8');

test('VPS migration runner is parseable, read-only by default, and requires explicit approval',()=>{
 const check=spawnSync('bash',['-n'],{input:script,encoding:'utf8'});
 assert.equal(check.status,0,check.stderr);
 assert.match(script,/mode="\$\{1:---check\}"/);
 assert.match(script,/PITACCO_CONFIRM_PRODUCTION_MIGRATIONS:-/);
 assert.match(script,/!= "YES"/);
 assert.match(script,/umask 077/);
});
test('Runner streams files into the actual Docker DB in one transaction',()=>{
 assert.match(script,/docker inspect "\$container"/);
 assert.match(script,/cat "\$migration_one" "\$migration_two" \| "\$\{psql_cmd\[@\]\}" -1 -f -/);
 assert.match(script,/docker exec -i "\$container" pg_restore -l < "\$backup"/);
 assert.match(script,/docker exec "\$container" pg_dump/);
 assert.match(script,/pitacco_private\.require_courier_arrival_and_proof/);
 assert.match(script,/pitacco_customer_phone_access/);
 assert.match(script,/pitacco_driver_complete_without_code/);
});
