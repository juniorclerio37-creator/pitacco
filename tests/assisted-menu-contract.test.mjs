import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
const read=p=>readFileSync(new URL('../'+p,import.meta.url),'utf8');
const sql=read('supabase/migrations/20261202120500_assisted_menu_intake.sql');
const ui=read('revisions/0.12/web/AssistedMenu.jsx');
const editor=read('revisions/0.12/web/AssistedCatalogEditor.jsx');
test('assisted menu retains private attachments and optional link',()=>{
 assert.match(sql,/'pitacco-assisted-menu',false,10485760/);
 assert.match(sql,/r\.source_link='' and not exists/);
 assert.match(ui,/Link \(opcional\)/);
});
test('publishing is versioned, scoped and additive',()=>{
 const p=sql.slice(sql.indexOf('create function public.pitacco_assisted_menu_publish'));
 assert.match(p,/pitacco_menu_import_allowed\(r\.store_id\)/);
 assert.match(p,/p_revision is distinct from r\.revision/);
 assert.match(p,/if r\.status='completed' then return r\.publish_summary/);
 assert.match(p,/pitacco_menu_import_apply\(r\.store_id,r\.catalog_draft,'add'/);
 assert.match(ui,/Aprovar e publicar/);
});
test('administrative draft is gated and supports complements',()=>{
 assert.match(sql,/control_require\('assistance',true\)/);
 assert.match(editor,/Adicionar complemento/);
 assert.match(editor,/revision!==row\.revision/);
});
// Static contract tests only; integration tests require a disposable Supabase database and two tenant accounts.
