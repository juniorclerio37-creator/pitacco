import test from 'node:test';
import assert from 'node:assert/strict';
import {createHash} from 'node:crypto';
import {execFileSync} from 'node:child_process';
import {loadCommercialRehearsal,commercialSqlFiles} from '../scripts/build-mp-commercial-rehearsal.mjs';
test('real commercial overlay order and rollback-only manifest',async()=>{
 const r=await loadCommercialRehearsal({revision:'a'.repeat(40)});
 assert.equal(r.manifest.productionApproved,false);
 assert.equal(r.manifest.rollbackOnly,true);
 assert.deepEqual(r.manifest.files.map(f=>f.name),commercialSqlFiles);
 assert.equal(r.manifest.sha256,createHash('sha256').update(r.sql).digest('hex'));
 assert.deepEqual([...r.sql.matchAll(/^\s*(begin|commit|rollback)\s*;\s*$/gmi)].map(m=>m[1].toLowerCase()),['begin','rollback']);
 assert.match(r.sql,/Commercial release must remain disabled/);
 await assert.rejects(loadCommercialRehearsal({revision:'main'}),{message:'invalid_revision'});
});
test('VPS timer script is valid and inert when disabled',()=>{
 const path=new URL('../supabase/ops/mercado-pago-renewal/tick.sh',import.meta.url).pathname;
 execFileSync('bash',['-n',path]);
 const result=execFileSync('bash',[path],{env:{PATH:process.env.PATH,PITACCO_MP_OAUTH_RENEWAL_TIMER_ENABLED:'false'},encoding:'utf8'});
 assert.match(result,/disabled/);
});
