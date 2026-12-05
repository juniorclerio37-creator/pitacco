import {readFile,mkdir,writeFile} from 'node:fs/promises';
import {createHash} from 'node:crypto';
import {pathToFileURL} from 'node:url';
import path from 'node:path';
// Ordered, reviewed overlay only. Never replay old migrations or CI fixtures.
export const unifiedSqlFiles=Object.freeze([
  "integration-hub-release.sql",
  "integration-hub-capabilities.sql",
  "integration-hub-vault.sql",
  "integration-hub-vault-pilot.sql",
  "integration-hub-partner-vault.sql",
  "integration-hub-partner-webhook-inbox.sql",
  "integration-hub-webhook-inbox.sql",
  "integration-hub-reconciliation-queue.sql",
  "integration-hub-dispatch-reservations.sql",
  "integration-hub-delivery-recovery-policy.sql",
  "integration-hub-partner-order-cards.sql",
  "integration-hub-store-activation.sql",
  "integration-hub-uber-token-cache.sql",
  "integration-delivery-hub-ledger.sql",
  "integration-hub-lalamove-merchant-setup.sql",
  "integration-configuration-visibility.sql",
  "integration-lalamove-merchant-inbox.sql",
  "integration-lalamove-merchant-registration.sql",
  "integration-hub-uber-merchant-setup.sql",
  "integration-uber-merchant-inbox.sql",
  "integration-hub-sandbox-reconciliation.sql",
  "integration-hub-sandbox-send-permit.sql",
  "integration-hub-route-basis.sql",
  "integration-hub-merchant-quote-preview.sql",
  "integration-hub-partner-quote-context.sql",
  "integration-hub-ifood-external-pre-pickup.sql",
  "integration-hub-customer-tracking-notice.sql",
  "own-delivery-return-workflow.sql",
  "own-delivery-return-finance.sql",
  "own-return-negative-balance.sql",
  "own-delivery-return-stock.sql",
  "own-delivery-return-beverages.sql",
  "own-delivery-return-close.sql",
  "own-delivery-return-push.sql",
  "own-delivery-return-tracking.sql",
  "incident-own-return-resolution.sql",
  "manual-dispatch-stale-gps.sql",
  "automatic-dispatch-idle-without-gps.sql",
  "own-return-visible-cancel-alert.sql",
  "own-return-compact-confirm.sql",
  "own-return-public-cancelled.sql"
]);
const sha256=s=>createHash('sha256').update(s).digest('hex');
export function extractTransactionBody(sql){
 const matches=[...sql.matchAll(/^[ \t]*(begin|commit|rollback)[ \t]*;[ \t]*\r?$/gmi)];
 if(matches.length!==2||matches[0][1].toLowerCase()!=='begin'||matches[1][1].toLowerCase()!=='commit'||sql.slice(matches[1].index+matches[1][0].length).trim()||sql.slice(0,matches[0].index).split(/\r?\n/).some(l=>l.trim()&&!l.trim().startsWith('--')))throw Error('unexpected_transaction_wrapper');
 return sql.slice(matches[0].index+matches[0][0].length,matches[1].index).trim();
}
export async function loadUnifiedSql({read=filename=>readFile(new URL('../docs/sql/'+filename,import.meta.url),'utf8'),revision}={}){
 if(!/^[a-f0-9]{40}$/.test(revision||''))throw Error('invalid_revision');
 const entries=[];
 for(const filename of unifiedSqlFiles){
  const sql=await read(filename);
  entries.push({filename,sha256:sha256(sql),body:extractTransactionBody(sql)});
 }
 const body=entries.map(e=>'-- '+e.filename+' sha256='+e.sha256+'\n'+e.body).join('\n\n');
 // Only emit a rollback-only review artifact. No executable production commit.
 const sql='-- REVIEW ONLY. DISPOSABLE DATABASE. NO PRODUCTION EXECUTION.\nBEGIN;\n'+body+'\nROLLBACK;\n';
 const manifest={revision,scope:'delivery-hub-and-own-returns',productionApproved:false,requiresProductionSchemaReconciliation:true,requiresVerifiedBackup:true,requiresRestoreRehearsal:true,rollbackOnly:true,files:entries.map(({filename,sha256})=>({filename,sha256})),rehearsalSha256:sha256(sql)};
 return {entries,sql,manifest};
}
const schemaSignatureSql=`
with objects as (
 select 'function:'||n.nspname||'.'||p.proname||':'||pg_get_function_identity_arguments(p.oid)||':'||pg_get_functiondef(p.oid)||':'||coalesce(p.proacl::text,'') value
 from pg_proc p join pg_namespace n on n.oid=p.pronamespace
 where n.nspname in ('public','pitacco_private') and p.prokind in ('f','p')
 union all select 'relation:'||n.nspname||'.'||c.relname||':'||c.relkind::text||':'||c.relrowsecurity::text||':'||c.relforcerowsecurity::text||':'||coalesce(c.relacl::text,'')
 from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname in ('public','pitacco_private')
 union all select 'column:'||n.nspname||'.'||c.relname||':'||a.attnum||':'||a.attname||':'||format_type(a.atttypid,a.atttypmod)||':'||a.attnotnull::text||':'||coalesce(pg_get_expr(d.adbin,d.adrelid),'')
 from pg_attribute a join pg_class c on c.oid=a.attrelid join pg_namespace n on n.oid=c.relnamespace left join pg_attrdef d on d.adrelid=a.attrelid and d.adnum=a.attnum where n.nspname in ('public','pitacco_private') and a.attnum>0 and not a.attisdropped
 union all select 'constraint:'||n.nspname||':'||c.conname||':'||pg_get_constraintdef(c.oid) from pg_constraint c join pg_namespace n on n.oid=c.connamespace where n.nspname in ('public','pitacco_private')
 union all select 'trigger:'||n.nspname||'.'||c.relname||':'||pg_get_triggerdef(t.oid) from pg_trigger t join pg_class c on c.oid=t.tgrelid join pg_namespace n on n.oid=c.relnamespace where n.nspname in ('public','pitacco_private') and not t.tgisinternal
 union all select 'index:'||schemaname||'.'||indexname||':'||indexdef from pg_indexes where schemaname in ('public','pitacco_private')
 union all select 'policy:'||schemaname||'.'||tablename||':'||policyname||':'||roles::text||':'||cmd||':'||coalesce(qual,'')||':'||coalesce(with_check,'') from pg_policies where schemaname in ('public','pitacco_private')
)
select md5(coalesce(string_agg(value,E'\\n' order by value),'')) signature from objects;
`;
export async function rehearseUnifiedRollback(db,entries,{env=process.env}={}){
 if(env.GITHUB_ACTIONS!=='true'||env.DATABASE_URL!=='postgres://postgres:isolated-ci-password@localhost:5432/postgres')throw Error('disposable_database_required');
 if(!Array.isArray(entries)||entries.length!==unifiedSqlFiles.length||entries.some((e,i)=>e.filename!==unifiedSqlFiles[i]))throw Error('invalid_overlay_order');
 const signature=async()=>{const r=await db.exec(schemaSignatureSql);if(typeof r?.rows?.[0]?.signature!=='string')throw Error('schema_signature_missing');return r.rows[0].signature};
 const before=await signature();
 const count=async()=>{const r=await db.exec('select (select count(*)::text from public.orders) orders,(select count(*)::text from public.deliveries) deliveries');return JSON.stringify(r.rows[0])};
 const beforeCounts=await count();
 await db.exec('begin;');
 try{
  for(const e of entries)await db.exec(e.body);
  const r=await db.exec("select to_regprocedure('public.pitacco_own_return_list(uuid)') is not null as returns_ready,to_regprocedure('public.pitacco_owner_99entrega_store_quote_authorize(uuid)') is not null as partner_ready,to_regprocedure('public.pitacco_lalamove_sandbox_prepare(uuid,uuid,text)') is not null as preparation_ready");
  if(!Object.values(r.rows[0]).every(x=>x===true))throw Error('expected_overlay_missing');
 }finally{await db.exec('rollback;')}
 if(await signature()!==before||await count()!==beforeCounts)throw Error('rollback_changed_baseline');
 return {rollbackVerified:true,files:entries.length};
}
if(process.argv[1]&&pathToFileURL(path.resolve(process.argv[1])).href===import.meta.url){
 const [revision,output]=process.argv.slice(2);
 if(!output)throw Error('output_directory_required');
 const {sql,manifest}=await loadUnifiedSql({revision});
 await mkdir(output,{recursive:true});
 await writeFile(path.join(output,'rehearsal-only.sql'),sql,{flag:'wx'});
 await writeFile(path.join(output,'manifest.json'),JSON.stringify(manifest,null,2)+'\n',{flag:'wx'});
 console.log('Prepared rollback-only SQL review artifact:',manifest.files.length,'files');
}
