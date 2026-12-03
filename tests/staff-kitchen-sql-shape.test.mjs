import {test} from 'node:test';import assert from 'node:assert/strict';import {readFileSync} from 'node:fs';
test('staff kitchen staging SQL has a single transaction and unique definitions',()=>{
 const sql=readFileSync(new URL('../docs/sql/staff-kitchen-access.sql',import.meta.url),'utf8');
 assert.equal((sql.match(/^commit;$/gm)||[]).length,1);
 const defs=[...sql.matchAll(/^create or replace function ([^(]+)\(/gm)].map(m=>m[1]);
 assert.equal(new Set(defs).size,defs.length);
 for(const tag of ['$modifier$','$item$','$orders$'])assert.equal(sql.split(tag).length,3);
});
