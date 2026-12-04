import {test} from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
test('staged sandbox SQL keeps a single transaction and intact quote/evidence definitions',()=>{
 const sql=readFileSync(new URL('../docs/sql/integration-hub-sandbox-send-permit.sql',import.meta.url),'utf8');
 const occurrences=re=>Array.from(sql.matchAll(re)).length;
 assert.equal(occurrences(/^begin;$/gm),1);
 assert.equal(occurrences(/^commit;$/gm),1);
 assert.equal(occurrences(/create or replace function public\.pitacco_owner_delivery_sandbox_evidence\(/g),1);
 assert.equal(occurrences(/create or replace function public\.pitacco_lalamove_sandbox_quote_record\(/g),1);
 const start=sql.indexOf('-- Trusted server-only enrollment');
 const end=sql.indexOf('-- Owner-only historical projection');
 assert.ok(start>0&&end>start);
 const body=sql.slice(start,end);
 assert.equal(Array.from(body.matchAll(/\$f\$/g)).length,2);
 assert.equal(Array.from(body.matchAll(/\$'/g)).length,4);
 assert.ok(!body.includes('pitacco_owner_delivery_sandbox_evidence'));
 assert.ok(!body.includes('commit;'));
});
