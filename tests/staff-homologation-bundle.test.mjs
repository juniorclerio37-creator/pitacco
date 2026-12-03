import test from 'node:test';import assert from 'node:assert/strict';
import {buildRehearsal,staffOverlays,stripTransaction} from '../scripts/staff-homologation-bundle.mjs';
test('rollback-only rehearsal matches staged overlay order and never reinstalls Flex history',()=>{
 const sql=buildRehearsal();
 assert.equal(staffOverlays.length,20);
 assert.equal(sql.match(/^-- Overlay: /gm).length,20);
 assert.equal(sql.match(/^begin;$/gm).length,1);
 assert.equal(sql.match(/^commit;$/gmi)?.length||0,0);
 assert.equal(sql.match(/^rollback;$/gm).length,1);
 assert.ok(sql.trimEnd().endsWith('rollback;'));
 assert.ok(sql.includes("current_database()<>'pitacco_staff_homolog'"));
 assert.ok(sql.includes('exists(select 1 from auth.users)'));
 assert.ok(!staffOverlays.includes('flex-rate-history.sql'));
 assert.ok(!staffOverlays.includes('print-windows-return-priority.sql'));
 assert.ok(sql.includes('PASS: overlays parsed and permission checks passed; rollback only'));
});
test('bundle rejects multiple transactions and psql escape commands',()=>{
 assert.throws(()=>stripTransaction('begin;\ncommit;\nbegin;\ncommit;','bad'));
 assert.throws(()=>stripTransaction('begin;\n\\connect postgres\ncommit;','bad'));
 assert.throws(()=>stripTransaction('select 1;\nbegin;\ncommit;','bad'));
});
