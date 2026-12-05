import test from 'node:test';
import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import {unifiedSqlFiles,extractTransactionBody,loadUnifiedSql,rehearseUnifiedRollback} from '../scripts/build-unified-migration-bundle.mjs';
const rev='a'.repeat(40);
test('review bundle matches the existing tested SQL overlay order; excludes all fixtures and commit',async()=>{
 const runner=await readFile(new URL('../revisions/0.12/web/tests/backend/run.mjs',import.meta.url),'utf8');
 const block=runner.slice(runner.indexOf("await db.exec(await fs.readFile(new URL('../../../docs/sql/integration-hub-release.sql"),runner.lastIndexOf('await db.close();'));
 const paths=[...block.matchAll(/(?:docs\/sql\/|")((?:integration-|own-delivery-return-|own-return-|incident-own-return-|manual-dispatch-|automatic-dispatch-)[a-z-]+\.sql)(?:'|")/g)].map(m=>m[1]);
 assert.deepEqual(paths,unifiedSqlFiles);
 const {sql,manifest}=await loadUnifiedSql({revision:rev});
 assert.equal(manifest.files.length,39);assert.equal(manifest.productionApproved,false);assert.equal(manifest.rollbackOnly,true);
 assert.match(sql,/^-- REVIEW ONLY/);assert.match(sql,/\nROLLBACK;\n$/);
 assert.equal([...sql.matchAll(/^begin;$/gmi)].length,1);
 assert.doesNotMatch(sql,/^commit;$/gmi);
 assert.ok(manifest.files.every(x=>/^[0-9a-f]{64}$/.test(x.sha256)));
});
test('unexpected transaction boundaries fail closed; rehearsal rejects a production URL',async()=>{
 assert.equal(extractTransactionBody('-- test\nbegin;\nselect 1;\ncommit;\n'),'select 1;');
 for(const sql of ['select 1;','begin;\ncommit;\nselect 1;','begin;\nrollback;\ncommit;','select 1;\nbegin;\ncommit;'])assert.throws(()=>extractTransactionBody(sql),/unexpected_transaction_wrapper/);
 await assert.rejects(rehearseUnifiedRollback({},[],{env:{GITHUB_ACTIONS:'true',DATABASE_URL:'postgres://production'}}),/disposable_database_required/);
});
