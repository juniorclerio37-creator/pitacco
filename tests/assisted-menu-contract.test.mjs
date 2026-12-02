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
 assert.match(p,/assisted_menu_merchant_allowed\(r\.store_id\)/);
 assert.match(p,/p_revision is distinct from r\.revision/);
 assert.match(p,/if r\.status='completed' then return r\.publish_summary/);
 assert.match(p,/pitacco_menu_import_apply\(r\.store_id,items,'add'/);
 assert.match(ui,/Aprovar e publicar/);
});
test('administrative draft is gated and supports complements',()=>{
 assert.match(sql,/control_require\('assistance',true\)/);
 assert.match(editor,/Adicionar complemento/);
 assert.match(editor,/revision!==row\.revision/);
});
// Static contract tests only; integration tests require a disposable Supabase database and two tenant accounts.
test('SQL body delimiters remain paired and migration has a single commit',()=>{
 assert.equal((sql.match(/\$\$/g)||[]).length,2*(sql.match(/^create function /gm)||[]).length);
 assert.equal((sql.match(/^commit;/gm)||[]).length,1);
 assert.doesNotMatch(sql,/ as \$$|^end \$;$/m);
});
test('product photos are private drafts and prepared only on approval',()=>{
 assert.match(sql,/'pitacco-assisted-product-photos',false,2097152/);
 assert.match(sql,/pitacco_assisted_photo_allowed\(name,true\)/);
 assert.match(ui,/if\(name==='publish'\)/);
 assert.match(ui,/await prepareApprovedPhotos/);
 assert.match(editor,/uploadDraftPhoto/);
});
test('notifications are persisted with per-user reads and tenant checks',()=>{
 assert.match(sql,/primary key\(event_id,user_id\)/);
 assert.match(sql,/create trigger assisted_menu_status_event/);
 assert.match(sql,/e\.audience=scope_audience and \(p_store is null or r\.store_id=p_store\)/);
 assert.match(ui,/<AssistedMenuNotices/);
});

test('approved compact support card keeps request actions and pagination',()=>{assert.match(ui,/Precisa de ajuda com o cardápio\?/);assert.match(ui,/Solicitar ajuda da equipe/);assert.match(ui,/Ver solicitações/);assert.match(ui,/admin\|\|showRequests/);assert.match(ui,/page>0\|\|rows.length>=25/);assert.match(ui,/mi-assisted-card/);});
