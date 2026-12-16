import { PGlite } from '@electric-sql/pglite';
import fs from 'node:fs/promises';
import {fileURLToPath} from 'node:url';
if(process.env.PITACCO_CI_STAFF_BASELINE_ONLY==='1'&&(process.env.GITHUB_ACTIONS!=='true'||process.env.DATABASE_URL!=='postgres://postgres:isolated-ci-password@localhost:5432/postgres'))throw Error('Staff baseline export is restricted to the disposable CI database');
let db;
if(process.env.DATABASE_URL){const {Client}=await import('pg');const pg=new Client({connectionString:process.env.DATABASE_URL});await pg.connect();db={exec:s=>pg.query(s),close:()=>pg.end()};}else db=new PGlite();
await db.exec(`
create role anon; create role authenticated; create role service_role bypassrls;
create schema auth; create schema storage;
create table auth.users(id uuid primary key,email text,phone text,phone_confirmed_at timestamptz,raw_user_meta_data jsonb default '{}',email_confirmed_at timestamptz,banned_until timestamptz);
create function auth.uid() returns uuid language sql stable as $authuid$ select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid $authuid$;
-- Supabase defines auth.jwt() in production. Stub only in isolated migration tests.
create function auth.jwt() returns jsonb language sql stable as $authjwt$ select coalesce(nullif(current_setting('request.jwt.claims',true),''),'{}')::jsonb $authjwt$;
grant usage on schema public,auth,storage to anon,authenticated,service_role;
grant execute on function auth.uid(),auth.jwt() to anon,authenticated,service_role;
alter default privileges in schema public grant all on tables to anon,authenticated,service_role;
alter default privileges in schema public grant all on sequences to anon,authenticated,service_role;
create table storage.buckets(id text primary key,name text,public boolean,file_size_limit bigint,allowed_mime_types text[]);
create table storage.objects(id uuid default gen_random_uuid(),bucket_id text,name text);
alter table storage.objects enable row level security;
create publication supabase_realtime;
-- TEST ONLY: isolated databases have no Supabase Vault extension.
-- Never include this fixture in the production schema or use real credentials.
create schema vault;
create table vault.secrets(id uuid primary key default gen_random_uuid(), name text, secret text not null, description text);
create view vault.decrypted_secrets as select id,name,secret as decrypted_secret,description from vault.secrets;
create function vault.create_secret(new_secret text,new_name text default null,new_description text default '') returns uuid language plpgsql as $testvault$ declare v uuid; begin insert into vault.secrets(name,secret,description) values(new_name,new_secret,new_description) returning id into v;return v;end $testvault$;
create function vault.update_secret(secret_id uuid,new_secret text default null,new_name text default null,new_description text default null) returns void language sql as $testvault$ update vault.secrets set secret=coalesce(new_secret,secret),name=coalesce(new_name,name),description=coalesce(new_description,description) where id=secret_id $testvault$;
revoke all on schema vault from public,anon,authenticated,service_role;
`);
const web=fileURLToPath(new URL('../../supabase/',import.meta.url));
const mobile=process.env.DG_ANDROID_SUPABASE || fileURLToPath(new URL('../../../android/supabase/',import.meta.url));
for(const file of [web+'schema.sql',web+'003_delivery.sql',mobile+'004_dispatch_mobile.sql',mobile+'005_routes_and_delivery_codes.sql',web+'006_dispatch_batches.sql',web+'007_marketplace_logistics.sql',web+'008_imports_external_delivery.sql',web+'009_menu_images_dispatch_policy.sql',web+'010_acceptance_printing.sql',web+'011_public_checkout.sql',web+'012_order_board.sql']){
 const sql=(await fs.readFile(file,'utf8')).replace('create extension if not exists pgcrypto;','');
 try{await db.exec(sql);console.log('PASS migration',file);}catch(e){console.error('FAIL migration',file,e.message,e.detail,e.where);process.exit(1);}
}
try{await db.exec(await fs.readFile(web+'tests/010_acceptance_printing.test.sql','utf8'));console.log('PASS SQL integration assertions');}catch(e){console.error('FAIL SQL assertions',e.message,e.detail,e.where);process.exit(1);}
try{await db.exec(await fs.readFile(web+'tests/011_public_checkout.test.sql','utf8'));console.log('PASS checkout SQL assertions');}catch(e){console.error('FAIL checkout',e.message,e.detail,e.where);process.exit(1);}
try{await db.exec(await fs.readFile(web+'tests/012_order_board.test.sql','utf8'));console.log('PASS order board SQL assertions');}catch(e){console.error('FAIL board',e.message,e.detail,e.where);process.exit(1);}
await db.exec(await fs.readFile(web+'013_logistics_routes.sql','utf8'));
console.log('PASS migration 013');
try{await db.exec(await fs.readFile(web+'tests/013_logistics_routes.test.sql','utf8'));console.log('PASS logistics SQL assertions');}catch(e){console.error('FAIL logistics',e.message,e.detail,e.where);process.exit(1);}
for(const file of ['011_public_checkout.test.sql','012_order_board.test.sql']){await db.exec(await fs.readFile(web+'tests/'+file,'utf8'));console.log('PASS post-logistics regression',file);}
const fixtureDirectory=new URL('./',import.meta.url);
await db.exec(await fs.readFile(web+'016_fideliza.sql','utf8'));
// No PostgreSQL 17, testes usam pgcrypto real. No PGlite, a extensão não
// existe; somente o harness isolado fornece emulação funcional.
const liteCryptoShim=String.raw`
-- Functional test-only round trip; production uses real pgcrypto in PostgreSQL CI.
create function extensions.pgp_sym_encrypt(document text, key text) returns bytea language sql as $lite$ select convert_to(document,'UTF8') $lite$;
create function extensions.pgp_sym_decrypt(document bytea, key text) returns text language sql as $lite$ select convert_from(document,'UTF8') $lite$;
-- Test-only byte generator for migrations requiring pgcrypto in PGlite.
create function extensions.gen_random_bytes(n integer) returns bytea
 language sql volatile as $lite$ select decode(substr(string_agg(md5(gen_random_uuid()::text),''),1,n*2),'hex') from generate_series(1,greatest(1,ceil(n/16.0)::integer)) $lite$;
create function extensions.hmac(document text, key text, algorithm text) returns bytea
 language sql immutable as $lite$ select convert_to(md5(document||key||algorithm),'UTF8') $lite$;
create function extensions.gen_salt(kind text, rounds integer) returns text
 language sql volatile as $lite$ select '$2a$11$'||substr(replace(gen_random_uuid()::text,'-',''),1,22) $lite$;
create function extensions.crypt(secret text, salt text) returns text
 language sql immutable as $lite$ select '$2a$11$'||substr(salt,8,22)||md5(secret||substr(salt,8,22)) $lite$;
`;
for (const file of ['fixture-schema.sql','production-function-fixture.sql']) {
 let sql=await fs.readFile(new URL(file,fixtureDirectory),'utf8');
 if(!process.env.DATABASE_URL&&file==='fixture-schema.sql')
  sql=sql.replace('create extension if not exists pgcrypto with schema extensions;',()=>liteCryptoShim);
 await db.exec(sql);
}
const migrationsDirectory=new URL('../../../supabase/migrations/',import.meta.url);
for (const file of (await fs.readdir(migrationsDirectory)).filter(name=>name.endsWith('.sql')).sort()) {
 let sql=await fs.readFile(new URL(file,migrationsDirectory),'utf8');
 if(!process.env.DATABASE_URL)
  sql=sql.replace('create extension if not exists pgcrypto with schema extensions;','-- PGlite: emulador usado somente em fixtures de teste');
 await db.exec(sql);
 console.log('PASS production compatibility migration',file);
}
await db.exec(await fs.readFile(new URL('../../../docs/sql/ready-confirmation.sql',import.meta.url),'utf8'));
console.log('PASS migration ready-confirmation.sql');
// Isolated auth fixtures model a real signed session for privileged admin mutations.
await db.exec(`
 alter table auth.sessions add column if not exists updated_at timestamptz default now();
 alter table auth.sessions add column if not exists not_after timestamptz;
 create function pg_temp.fixture_user_session() returns trigger language plpgsql as $fixture$ begin insert into auth.sessions(id,user_id) values(new.id,new.id) on conflict do nothing;return new;end $fixture$;
 create trigger fixture_user_session after insert on auth.users for each row execute function pg_temp.fixture_user_session();
 create or replace function auth.jwt() returns jsonb language sql stable as $fixture$ select jsonb_build_object('session_id',auth.uid(),'aal','aal2')||coalesce(nullif(current_setting('request.jwt.claims',true),''),'{}')::jsonb $fixture$;
 select set_config('request.jwt.claims','{"aal":"aal2"}',false);
`);
// Positive no-code courier proof runs ONLY in the ephemeral CI database.
if(process.env.DATABASE_URL){
 try{
  await db.exec(await fs.readFile(new URL('own-delivery-without-code-positive.test.sql',fixtureDirectory),'utf8'));
  console.log('PASS authorised own-delivery completion without PIN, audit, replay, rollback');
 }catch(error){
  console.error('FAIL authorised own-delivery without PIN',error.message,error.detail,error.where);
  throw error;
 }
}
// This covers both official iFood CONCLUDED event/order race orders.
if(process.env.DATABASE_URL){
 try{
  await db.exec(await fs.readFile(new URL('ifood-terminal-races.test.sql',fixtureDirectory),'utf8'));
  console.log('PASS official iFood terminal status synced for both ordering races, rollback');
 }catch(error){
  console.error('FAIL iFood terminal races',error.message,error.detail,error.where);
  throw error;
 }
}
// Legacy SQL fixtures intentionally insert raw stores and test their original subscription rules.
// This switch is only used in the isolated test database, never in production.
// The mandatory-plan integration test below explicitly enables the production default and verifies all channels.
await db.exec('update pitacco_private.commercial_billing_control set require_selected_plan=false where singleton');
for (const file of ['checkout-variants.test.sql','fideliza-runtime.test.sql','fiado-credit.test.sql','store-trial.test.sql','inventory.test.sql','inventory-options.test.sql','cancelled-beverage-returns.test.sql','order-decisions.test.sql','active-order-cancellation.test.sql','incident-whatsapp.test.sql','financial-report.test.sql','scheduled-orders.test.sql','operational-alerts.test.sql','subscription-entitlement.test.sql','asaas-subscription.test.sql','delivery-tracking.test.sql','marketplace-settlements.test.sql','admin-homologation.test.sql','platform-owner.test.sql','storefront-settings.test.sql','payment-pricing-drafts.test.sql','confirmed-payment-prices.test.sql','delivery-pricing.test.sql','verified-delivery-addresses.test.sql','support-center.test.sql','incident-monitor.test.sql','storefront-design.test.sql','menu-category-icons.test.sql','store-opening-hours.test.sql','onboarding-preflight.test.sql','windows-presence.test.sql','windows-paper-confirmation.test.sql','ifood-events.test.sql','ifood-arrival-dispatch-gate.test.sql','owner-platform-dashboard.test.sql','commercial-plans.test.sql','flex-fixo-cutover.test.sql','asaas-recovery.test.sql','app-releases.test.sql','courier-push.test.sql','delivery-reassignment.test.sql','checkout-priority-recovery.test.sql','self-service-plan.test.sql','asaas-store-isolation.test.sql','manual-proof-identity.test.sql','legacy-payer-registration.test.sql','unified-store-registration.test.sql','store-profile-logo.test.sql','owner-copy-catalog.test.sql','business-insights.test.sql','control-center.test.sql','ready-confirmation.test.sql','assisted-menu.test.sql','print-current-orders.test.sql','android-print-exclusive.test.sql','merchant-push.test.sql']) {
 try {
  await db.exec(await fs.readFile(new URL(file,fixtureDirectory),'utf8'));
 } catch (error) {
  console.error('FAIL SQL regression',file,error.message,error.detail,error.where);
  process.exit(1);
 }
 console.log('PASS SQL regression',file);
}
// Match the live VPS order: Flex history is already installed before staff rollout.
await db.exec(await fs.readFile(new URL('../../../docs/sql/flex-rate-history.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('flex-rate-history.test.sql',fixtureDirectory),'utf8'));
await db.exec(await fs.readFile(new URL('../../../docs/sql/control-owner-plan-change.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('control-owner-plan-change.test.sql',fixtureDirectory),'utf8'));
await db.exec(await fs.readFile(new URL('../../../docs/sql/control-directory-metrics.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('control-directory-metrics.test.sql',fixtureDirectory),'utf8'));
await db.exec(await fs.readFile(new URL('99food-operational-admission.test.sql',fixtureDirectory),'utf8'));
await db.exec(await fs.readFile(new URL('../../../docs/sql/99food-sandbox-action-journal.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('99food-sandbox-action-journal.test.sql',fixtureDirectory),'utf8'));
console.log('PASS 99Food private action journal');
await db.exec(await fs.readFile(new URL('../../../docs/sql/99food-sandbox-preparation-requests.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('99food-sandbox-preparation-requests.test.sql',fixtureDirectory),'utf8'));
console.log('PASS 99Food merchant request queue');
await db.exec(await fs.readFile(new URL('../../../docs/sql/99food-sandbox-delivery-completion.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('99food-sandbox-delivery-completion.test.sql',fixtureDirectory),'utf8'));
console.log('PASS 99Food official delivery proof');
await db.exec(await fs.readFile(new URL('../../../docs/sql/99food-sandbox-courier-context.sql',import.meta.url),'utf8'));
await db.exec(`do $courier_privileges$ begin assert not has_function_privilege('anon','public.pitacco_99food_driver_context(uuid)','EXECUTE'); assert not has_table_privilege('authenticated','pitacco_private.food99_courier_pilots','INSERT'); end $courier_privileges$;`);
console.log('PASS 99Food courier context privileges');
await db.exec(await fs.readFile(new URL('../../../docs/sql/99food-sandbox-print.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('99food-sandbox-print.test.sql',fixtureDirectory),'utf8'));
console.log('PASS 99Food confirmed printing');
await db.exec(await fs.readFile(new URL('../../../docs/sql/99food-production-admission.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('../../../docs/sql/99food-production-actions.sql',import.meta.url),'utf8'));
 await db.exec(await fs.readFile(new URL('../../../docs/sql/99food-production-partner-status.sql',import.meta.url),'utf8'));
 await db.exec(await fs.readFile(new URL('../../../docs/sql/99food-production-own-journal.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('99food-production-admission.test.sql',fixtureDirectory),'utf8'));
console.log('PASS 99Food production admission disabled-by-default, exact payments and deduplication');

console.log('PASS establishment directory metrics');
console.log('PASS administrative plan change');
console.log('PASS deployed Flex baseline before staff overlays');
// #409 candidate rehearsal: do not install in any production or non-disposable
// external database. The SQL fixture contains BEGIN/ROLLBACK and the exact schema.
if(!process.env.DATABASE_URL||(process.env.GITHUB_ACTIONS==='true'&&process.env.DATABASE_URL==='postgres://postgres:isolated-ci-password@localhost:5432/postgres')){
 const candidateDir=new URL('../../../infra/multilojas/',import.meta.url);
 const schema=await fs.readFile(new URL('schema_candidate.sql',candidateDir),'utf8');
 const fixture=await fs.readFile(new URL('schema_candidate_test.sql',candidateDir),'utf8');
 const include=String.fromCharCode(92)+'ir schema_candidate.sql';
 if(fixture.split(include).length!==2||!fixture.trimEnd().endsWith('rollback;'))throw Error('Invalid multilojas rehearsal wrapper');
 await db.exec(fixture.replace(include,()=>schema));
 await db.exec("do $multilojas_rollback$ begin assert to_regclass('pitacco_private.marketplace_99food_runtime_v2') is null; assert to_regclass('pitacco_private.marketplace_connections_v2') is null; assert to_regclass('pitacco_private.marketplace_brand_current_v2') is null; assert to_regclass('pitacco_private.marketplace_logo_assets_v2') is null; assert to_regclass('pitacco_private.marketplace_order_identity_v2') is null; assert to_regclass('pitacco_private.marketplace_brand_revisions_v2') is null; assert not exists(select 1 from storage.buckets where id='pitacco-marketplace-logos'); assert not exists(select 1 from pg_catalog.pg_policies where schemaname='storage' and policyname='marketplace_logos_no_direct_client_access_v2'); end $multilojas_rollback$;");
 console.log('PASS #409 six slots, immutable brand revisions, logo scope and full rollback');
}

// Dedicated CI rehearsal: stop at the pre-staff schema for a schema-only clone.
// This is a test harness switch, not a migration or production entry point.
if(process.env.PITACCO_CI_STAFF_BASELINE_ONLY==='1'){
 const fingerprint=await db.exec(await fs.readFile(new URL('../../../infra/multilojas/production_fingerprint.sql',import.meta.url),'utf8'));
console.log('MULTILOJAS_BASELINE_FINGERPRINT '+JSON.stringify(fingerprint.rows?.[0]?.inventory??fingerprint[0]?.rows?.[0]?.inventory??null));
await db.close();
 console.log('PASS pre-staff baseline prepared for rollback rehearsal');
 process.exit(0);
}

// User-approved independent device queues supersede the exclusive priority overlay.
// Legacy production regressions above remain intact during client migration.
await db.exec(await fs.readFile(new URL('../../../docs/sql/device-print-independent.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('device-print-independent.test.sql',fixtureDirectory),'utf8'));
await db.exec(await fs.readFile(new URL('../../../docs/sql/store-delivery-print-preference.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('store-delivery-print-preference.test.sql',fixtureDirectory),'utf8'));
await db.exec(await fs.readFile(new URL('../../../docs/sql/ifood-original-delivery-point.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('ifood-original-delivery-point.test.sql',fixtureDirectory),'utf8'));
console.log('PASS independent per-device print routes and queues');
// Staged staff configuration only; not a live migration until the enforcement audit is complete.
await db.exec(await fs.readFile(new URL('../../../docs/sql/staff-access-proposals.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('staff-access-proposals.test.sql',fixtureDirectory),'utf8'));
console.log('PASS staff access proposal isolation and audit');
await db.exec(await fs.readFile(new URL('../../../docs/sql/staff-kitchen-access.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('staff-kitchen-access.test.sql',fixtureDirectory),'utf8'));
console.log('PASS staff kitchen capability isolation and revocation');
await db.exec(await fs.readFile(new URL('../../../docs/sql/staff-invitations.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('staff-invitations.test.sql',fixtureDirectory),'utf8'));
console.log('PASS staff invitation replay, verified email, and cancellation (historical staging baseline)');
await db.exec(await fs.readFile(new URL('../../../docs/sql/staff-orders-only-scope.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('staff-orders-only-scope.test.sql',fixtureDirectory),'utf8'));
console.log('PASS final staff operational-only authorization');
await db.exec(await fs.readFile(new URL('../../../docs/sql/staff-order-modifiers.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('staff-order-modifiers.test.sql',fixtureDirectory),'utf8'));
console.log('PASS staff order modifiers and canonical pricing');
await db.exec(await fs.readFile(new URL('../../../docs/sql/staff-cash-pickup.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('staff-cash-pickup.test.sql',fixtureDirectory),'utf8'));
console.log('PASS staff cash pickup immediate and deferred payment');
await db.exec(await fs.readFile(new URL('../../../docs/sql/staff-counter-anonymous.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('staff-counter-anonymous.test.sql',fixtureDirectory),'utf8'));
console.log('PASS staff anonymous cash counter and CRM exclusion');
await db.exec(await fs.readFile(new URL('../../../docs/sql/staff-counter-external-payments.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('staff-counter-external-payments.test.sql',fixtureDirectory),'utf8'));
console.log('PASS staff configured anonymous counter payments');
await db.exec(await fs.readFile(new URL('../../../docs/sql/shared-pos-anonymous-counter.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('shared-pos-anonymous-counter.test.sql',fixtureDirectory),'utf8'));
console.log('PASS shared merchant and staff anonymous counter');
await db.exec(await fs.readFile(new URL('../../../docs/sql/waiter-shared-pos.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('waiter-shared-pos.test.sql',fixtureDirectory),'utf8'));
console.log('PASS exclusive waiter shared counter POS');
await db.exec(await fs.readFile(new URL('../../../docs/sql/local-service-foundation.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('local-service-foundation.test.sql',fixtureDirectory),'utf8'));
console.log('PASS local service settings, table isolation and private tab lifecycle');
await db.exec(await fs.readFile(new URL('../../../docs/sql/local-service-launch.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('local-service-launch.test.sql',fixtureDirectory),'utf8'));
console.log('PASS atomic local service order launch, isolation, queue and deferred payment');
await db.exec(await fs.readFile(new URL('../../../docs/sql/local-service-overview.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('local-service-overview.test.sql',fixtureDirectory),'utf8'));
console.log('PASS manager-only local service overview and order detail');
await db.exec(await fs.readFile(new URL('../../../docs/sql/local-service-close.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('local-service-close.test.sql',fixtureDirectory),'utf8'));
console.log('PASS local service full settlement and idempotency');
await db.exec(await fs.readFile(new URL('../../../docs/sql/local-service-priced-close.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('local-service-priced-close.test.sql',fixtureDirectory),'utf8'));
console.log('PASS priced local service settlement, revision, allocation and idempotency');
await db.exec(await fs.readFile(new URL('../../../docs/sql/local-service-history.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('local-service-history.test.sql',fixtureDirectory),'utf8'));
console.log('PASS manager-only local service history and immutable settlement snapshot');
await db.exec(await fs.readFile(new URL('../../../docs/sql/local-service-optional-service-fee.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('local-service-optional-service-fee.test.sql',fixtureDirectory),'utf8'));
console.log('PASS optional service fee, cashier authority, receipt allocation and commission base');
await db.exec(await fs.readFile(new URL('../../../docs/sql/pos-identified-counter.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('pos-identified-counter.test.sql',fixtureDirectory),'utf8'));
console.log('PASS identified waiter counter configured payments and idempotency');
await db.exec(await fs.readFile(new URL('../../../docs/sql/local-service-cashier-guard.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('local-service-cashier-guard.test.sql',fixtureDirectory),'utf8'));
console.log('PASS cashier-only receipt guards and paid-order cancellation protection');
await db.exec(await fs.readFile(new URL('flex-rate-history.test.sql',fixtureDirectory),'utf8'));
console.log('PASS effective Flex cycle rates, invoice history and store override');
await db.exec('update pitacco_private.commercial_billing_control set require_selected_plan=true where singleton');
await db.exec(await fs.readFile(new URL('mandatory-plan.test.sql',fixtureDirectory),'utf8'));
console.log('PASS SQL regression mandatory-plan.test.sql');
// Optional atomic rollback rehearsal on the same isolated PostgreSQL baseline.
// This is never enabled for a remote or local production database.
if(process.env.PITACCO_CI_UNIFIED_ROLLBACK==='1'){
 const {loadUnifiedSql,rehearseUnifiedRollback}=await import('../../../scripts/build-unified-migration-bundle.mjs');
 const {entries}=await loadUnifiedSql({revision:process.env.GITHUB_SHA});
 console.log('PASS unified overlay transactional rollback rehearsal',await rehearseUnifiedRollback(db,entries));
}
await db.exec(await fs.readFile(new URL('../../../docs/sql/integration-hub-release.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('integration-hub-release.test.sql',fixtureDirectory),'utf8'));
console.log('PASS integration global release, MFA and merchant isolation');
await db.exec(await fs.readFile(new URL('../../../docs/sql/integration-hub-capabilities.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('integration-hub-capabilities.test.sql',fixtureDirectory),'utf8'));
console.log('PASS integration effective capabilities and store isolation');
await db.exec(await fs.readFile(new URL('../../../docs/sql/integration-hub-vault.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('../../../docs/sql/integration-hub-vault-pilot.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('integration-hub-vault-pilot.test.sql',fixtureDirectory),'utf8'));
console.log('PASS integration vault pilot authorization and replay protection');
await db.exec(await fs.readFile(new URL('../../../docs/sql/mercado-pago-platform-vault.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('mercado-pago-platform-vault.test.sql',fixtureDirectory),'utf8'));
console.log('PASS Mercado Pago platform vault isolation');
await db.exec(await fs.readFile(new URL('../../../docs/sql/mercado-pago-webhook-sandbox.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('mercado-pago-webhook-sandbox.test.sql',fixtureDirectory),'utf8'));
await db.exec(await fs.readFile(new URL('../../../docs/sql/mercado-pago-webhook-production.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('mercado-pago-webhook-production.test.sql',fixtureDirectory),'utf8'));
console.log('PASS Mercado Pago sandbox webhook inbox');
await db.exec(await fs.readFile(new URL('../../../docs/sql/integration-hub-partner-vault.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('integration-hub-partner-vault.test.sql',fixtureDirectory),'utf8'));
console.log('PASS partner vault authorization, isolation and replay protection');
await db.exec(await fs.readFile(new URL('../../../docs/sql/integration-hub-partner-webhook-inbox.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('integration-hub-partner-webhook-inbox.test.sql',fixtureDirectory),'utf8'));
console.log('PASS partner webhook inbox isolation, replay and credential rotation');
await db.exec(await fs.readFile(new URL('../../../docs/sql/integration-hub-webhook-inbox.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('integration-hub-webhook-inbox.test.sql',fixtureDirectory),'utf8'));
console.log('PASS integration webhook inbox isolation and idempotency');
await db.exec(await fs.readFile(new URL('../../../docs/sql/integration-hub-reconciliation-queue.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('integration-hub-reconciliation-queue.test.sql',fixtureDirectory),'utf8'));
console.log('PASS integration reconciliation queue leases and retries');
await db.exec(await fs.readFile(new URL('../../../docs/sql/integration-hub-dispatch-reservations.sql',import.meta.url),'utf8'));
// The dispatch regression also checks the owner evidence projection below.
await db.exec(await fs.readFile(new URL('../../../docs/sql/integration-hub-delivery-recovery-policy.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('../../../docs/sql/integration-hub-partner-order-cards.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('integration-hub-delivery-settings.test.sql',fixtureDirectory),'utf8'));
console.log('PASS integration delivery preferences and order card isolation');
await db.exec(await fs.readFile(new URL('../../../docs/sql/integration-hub-store-activation.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('integration-hub-store-activation.test.sql',fixtureDirectory),'utf8'));
console.log('PASS integration store activation and global pause');
await db.exec(await fs.readFile(new URL('../../../docs/sql/integration-hub-uber-token-cache.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('integration-hub-uber-token-cache.test.sql',fixtureDirectory),'utf8'));
console.log('PASS Uber BYOK token cache');
await db.exec(await fs.readFile(new URL('../../../docs/sql/integration-delivery-hub-ledger.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('integration-delivery-hub-ledger.test.sql',fixtureDirectory),'utf8'));
console.log('PASS unified delivery quote ledger and reservation isolation');
await db.exec(await fs.readFile(new URL('../../../docs/sql/integration-hub-lalamove-merchant-setup.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('integration-hub-lalamove-merchant-setup.test.sql',fixtureDirectory),'utf8'));
await db.exec(await fs.readFile(new URL('../../../docs/sql/mercado-pago-production-pilot-oauth.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('mercado-pago-production-pilot-oauth.test.sql',fixtureDirectory),'utf8'));
await db.exec(await fs.readFile(new URL('../../../docs/sql/mercado-pago-production-account-confirmation.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('mercado-pago-production-account-confirmation.test.sql',fixtureDirectory),'utf8'));
await db.exec(await fs.readFile(new URL('../../../docs/sql/mercado-pago-production-pix-pilot.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('mercado-pago-production-pix-pilot.test.sql',fixtureDirectory),'utf8'));
await db.exec(await fs.readFile(new URL('../../../docs/sql/integration-configuration-visibility.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('integration-configuration-visibility.test.sql',fixtureDirectory),'utf8'));
await db.exec(await fs.readFile(new URL('../../../docs/sql/mercado-pago-production-merchant-session.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('mercado-pago-production-merchant-session.test.sql',fixtureDirectory),'utf8'));
await db.exec(await fs.readFile(new URL('../../../docs/sql/mercado-pago-production-pix-recovery.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('mercado-pago-production-pix-recovery.test.sql',fixtureDirectory),'utf8'));
await db.exec(await fs.readFile(new URL('../../../docs/sql/mercado-pago-pilot-webhook-confirmation.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('mercado-pago-pilot-webhook-confirmation.test.sql',fixtureDirectory),'utf8'));
await db.exec(await fs.readFile(new URL('../../../docs/sql/mercado-pago-commercial-oauth-enrollment.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('mercado-pago-commercial-oauth-enrollment.test.sql',fixtureDirectory),'utf8'));
await db.exec(await fs.readFile(new URL('../../../docs/sql/mercado-pago-commercial-pix-intents.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('mercado-pago-commercial-pix-intents.test.sql',fixtureDirectory),'utf8'));
await db.exec(await fs.readFile(new URL('../../../docs/sql/mercado-pago-commercial-order-gate.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('mercado-pago-commercial-order-gate.test.sql',fixtureDirectory),'utf8'));
await db.exec(await fs.readFile(new URL('../../../docs/sql/mercado-pago-commercial-checkout-preparation.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('../../../docs/sql/mercado-pago-commercial-checkout-finalization.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('../../../docs/sql/mercado-pago-commercial-webhook.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('../../../docs/sql/mercado-pago-commercial-rollout-scope.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('../../../docs/sql/mercado-pago-cancelled-payment-review.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('mercado-pago-commercial-checkout-preparation.test.sql',fixtureDirectory),'utf8'));
await db.exec(await fs.readFile(new URL('integration-hub-99entrega-store-vault.test.sql',fixtureDirectory),'utf8'));
console.log('PASS 99Entrega store credential scope and global isolation');
console.log('PASS Lalamove merchant credential enrollment and environment isolation');
await db.exec(await fs.readFile(new URL('../../../docs/sql/integration-lalamove-merchant-inbox.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('integration-lalamove-merchant-inbox.test.sql',fixtureDirectory),'utf8'));
console.log('PASS Lalamove merchant webhook inbox');
await db.exec(await fs.readFile(new URL('../../../docs/sql/integration-lalamove-merchant-registration.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('integration-lalamove-merchant-registration.test.sql',fixtureDirectory),'utf8'));
console.log('PASS Lalamove merchant webhook registration');
await db.exec(await fs.readFile(new URL('../../../docs/sql/integration-hub-uber-merchant-setup.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('integration-hub-uber-merchant-setup.test.sql',fixtureDirectory),'utf8'));
console.log('PASS Uber Direct merchant enrollment and cached OAuth token');
await db.exec(await fs.readFile(new URL('../../../docs/sql/integration-uber-merchant-inbox.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('integration-uber-merchant-inbox.test.sql',fixtureDirectory),'utf8'));
console.log('PASS Uber merchant webhook inbox and customer isolation');
await db.exec(await fs.readFile(new URL('../../../docs/sql/integration-hub-sandbox-reconciliation.sql',import.meta.url),'utf8'));
// Reconciliation cancellation tests require the synthetic scenario table.
await db.exec(await fs.readFile(new URL('../../../docs/sql/integration-hub-sandbox-send-permit.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('integration-hub-dispatch-reservations.test.sql',fixtureDirectory),'utf8'));
console.log('PASS integration confirmed dispatch and duplicate prevention');
await db.exec(await fs.readFile(new URL('integration-hub-sandbox-reconciliation.test.sql',fixtureDirectory),'utf8'));
console.log('PASS sandbox delivery reconciliation isolation and lease');
await db.exec(await fs.readFile(new URL('integration-hub-sandbox-send-permit.test.sql',fixtureDirectory),'utf8'));
console.log('PASS one-use Lalamove sandbox send permits');
await db.exec(await fs.readFile(new URL('integration-hub-uber-send-permit.test.sql',fixtureDirectory),'utf8'));
console.log('PASS one-use Uber sandbox send permits');
await db.exec(await fs.readFile(new URL('../../../docs/sql/integration-hub-route-basis.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('../../../docs/sql/integration-hub-merchant-quote-preview.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('integration-hub-merchant-quote-preview.test.sql',fixtureDirectory),'utf8'));
console.log('PASS merchant quote preview with current tenant and production account scope');
await db.exec(await fs.readFile(new URL('../../../docs/sql/integration-hub-partner-quote-context.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('integration-hub-route-basis.test.sql',fixtureDirectory),'utf8'));
console.log('PASS trusted partner route basis and location isolation');
// Unified return package: explicit ordering, isolated fixtures only.
// These staged SQL files are deliberately not auto-applied to production.
for(const [sql,regression] of [
 [
  "integration-hub-ifood-external-pre-pickup.sql",
  "integration-hub-ifood-return-receipt.test.sql"
 ],
 [
  "integration-hub-customer-tracking-notice.sql",
  "integration-hub-customer-tracking-notice.test.sql"
 ],
 [
  "own-delivery-return-workflow.sql",
  "own-delivery-return-workflow.test.sql"
 ],
 [
  "own-delivery-return-finance.sql",
  "own-return-finance.test.sql"
 ],
 [
  "own-return-negative-balance.sql",
  "own-return-negative-balance.test.sql"
 ],
 [
  "own-delivery-return-stock.sql",
  null
 ],
 [
  "own-delivery-return-beverages.sql",
  "own-return-beverages.test.sql"
 ],
 [
  "own-delivery-return-close.sql",
  "own-return-close.test.sql"
 ],
 [
  "own-delivery-return-push.sql",
  null
 ],
 [
  "own-delivery-return-tracking.sql",
  "own-return-tracking.test.sql"
 ],
 [
  "incident-own-return-resolution.sql",
  "incident-own-return-resolution.test.sql"
 ]
]){
 try{
  await db.exec(await fs.readFile(new URL('../../../docs/sql/'+sql,import.meta.url),'utf8'));
  console.log('PASS staged return dependency',sql);
  if(regression){await db.exec(await fs.readFile(new URL(regression,fixtureDirectory),'utf8'));console.log('PASS staged return SQL regression',regression);}
 }catch(e){console.error('FAIL staged return validation',sql,regression,e.message,e.detail,e.where);throw e}
}
await db.exec(await fs.readFile(new URL('../../../docs/sql/manual-dispatch-stale-gps.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('../../../docs/sql/automatic-dispatch-idle-without-gps.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('dispatch-idle-without-gps.test.sql',fixtureDirectory),'utf8'));
console.log('PASS automatic idle and manual dispatch without GPS; route guards preserved');
await db.exec(await fs.readFile(new URL('../../../docs/sql/99food-sandbox-dispatch.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('99food-sandbox-dispatch.test.sql',fixtureDirectory),'utf8'));
console.log('PASS 99Food ready delivery and dispatch');
await db.exec(await fs.readFile(new URL('../../../docs/sql/own-return-visible-cancel-alert.sql',import.meta.url),'utf8'));
await db.exec(`do $check$ begin assert strpos(pg_get_functiondef('public.pitacco_own_return_list(uuid)'::regprocedure),'return_event_id')>0; assert exists(select 1 from pg_trigger where tgname='own_return_on_order_cancel' and not tgisinternal); end $check$;`);
console.log('PASS return event projection and cancellation trigger');
await db.exec(await fs.readFile(new URL('../../../docs/sql/own-return-compact-confirm.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('own-return-compact-confirm.test.sql',fixtureDirectory),'utf8'));
console.log('PASS compact return historic price and permission validation');
await db.exec(await fs.readFile(new URL('../../../docs/sql/own-return-public-cancelled.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('own-return-public-cancelled.test.sql',fixtureDirectory),'utf8'));
console.log('PASS public cancellation priority and completed return privacy');
await db.exec(await fs.readFile(new URL('../../../docs/sql/99food-sandbox-intake.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('../../../docs/sql/99food-sandbox-cancellation.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('99food-sandbox-cancellation.test.sql',fixtureDirectory),'utf8'));
console.log('PASS 99Food official cancellation and physical return');
await db.exec(await fs.readFile(new URL('../../../docs/sql/99food-sandbox-auto-accept.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('99food-sandbox-auto-accept.test.sql',fixtureDirectory),'utf8'));
console.log('PASS 99Food automatic acceptance policy and journal identity');
await db.exec(await fs.readFile(new URL('../../../docs/sql/99food-sandbox-merchant-cancel.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('99food-sandbox-merchant-cancel.test.sql',fixtureDirectory),'utf8'));
await db.exec(await fs.readFile(new URL('../../../docs/sql/99food-sandbox-official-reconciliation.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('99food-sandbox-official-reconciliation.test.sql',fixtureDirectory),'utf8'));
await db.exec(await fs.readFile(new URL('../../../docs/sql/99food-sandbox-manual-dispatch.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('99food-sandbox-manual-dispatch.test.sql',fixtureDirectory),'utf8'));
await db.exec(await fs.readFile(new URL('../../../docs/sql/99food-sandbox-authorized-test-courier.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('99food-sandbox-authorized-test-courier.test.sql',fixtureDirectory),'utf8'));
console.log('PASS 99Food merchant cancellation queue and proof');
await db.exec(await fs.readFile(new URL('../../../docs/sql/99food-sandbox-legacy-completion.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('../../../docs/sql/99food-sandbox-merchant-history.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('99food-sandbox-legacy-completion.test.sql',fixtureDirectory),'utf8'));
console.log('PASS 99Food legacy and verified-code completion, route closure and privilege checks');
 await db.exec(await fs.readFile(new URL('../../../docs/sql/99food-production-own-completion.sql',import.meta.url),'utf8'));
 await db.exec(await fs.readFile(new URL('99food-production-own-completion.test.sql',fixtureDirectory),'utf8'));
 console.log('PASS 99Food production official PIN completion and route isolation');
if(!process.env.DATABASE_URL||(process.env.GITHUB_ACTIONS==='true'&&process.env.DATABASE_URL==='postgres://postgres:isolated-ci-password@localhost:5432/postgres')){
 const folder=new URL('../../../infra/multilojas/',import.meta.url);
 const base=await fs.readFile(new URL('schema_candidate.sql',folder),'utf8');
 const late=await fs.readFile(new URL('schema_candidate_own_completion.sql',folder),'utf8');
 const test=await fs.readFile(new URL('schema_candidate_own_completion_test.sql',folder),'utf8');
 await db.exec('begin;\n'+base+'\n'+late+'\n'+test+'\nrollback;');
 console.log('PASS #409 scoped full-schema courier PIN completion and payment protection');
 const operational=await fs.readFile(new URL('schema_candidate_operational_finance.sql',folder),'utf8');
 const operationalTest=await fs.readFile(new URL('schema_candidate_operational_finance_test.sql',folder),'utf8');
 await db.exec('begin;\n'+base+'\n'+operational+'\n'+operationalTest+'\nrollback;');
 console.log('PASS #409 operational admission, isolated payment proof and final reconciliation');
 const operationalOwn=await fs.readFile(new URL('schema_candidate_operational_own_test.sql',folder),'utf8');
 await db.exec('begin;\n'+base+'\n'+late+'\n'+operational+'\n'+operationalTest+'\n'+operationalOwn+'\nrollback;');
 console.log('PASS #409 unknown-finance own-fleet cash/Pix, physical PIN and final reconciliation');
 const primaryGuard=await fs.readFile(new URL('schema_candidate_legacy_finance_fixture.sql',folder),'utf8');
 const coexist=await fs.readFile(new URL('schema_candidate_finance_coexistence.sql',folder),'utf8');
 const coexistTest=await fs.readFile(new URL('schema_candidate_finance_coexistence_test.sql',folder),'utf8');
 await db.exec('begin;\n'+base+'\n'+late+'\n'+operational+'\n'+primaryGuard+'\n'+coexist+'\n'+operationalTest+'\n'+operationalOwn+'\n'+coexistTest+'\nrollback;');
 console.log('PASS #409 legacy and scoped operational finance guards coexist');
}

// Exercise #399 only after the baseline and all existing regressions.
// This runner provisions a disposable database; do not run against a live DB.
await db.exec(await fs.readFile(new URL('courier-live-custody-baseline.sql',fixtureDirectory),'utf8'));
await db.exec(await fs.readFile(new URL('../../../docs/sql/courier-pickup-group-and-queue-return-candidate.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('courier-pickup-group-full-schema.test.sql',fixtureDirectory),'utf8'));
console.log('PASS #399 full repository schema: real assignment, queue return, collection and batch departure');
if(!process.env.DATABASE_URL||(process.env.GITHUB_ACTIONS==='true'&&process.env.DATABASE_URL==='postgres://postgres:isolated-ci-password@localhost:5432/postgres')){
 const folder=new URL('../../../infra/multilojas/',import.meta.url);
 const base=await fs.readFile(new URL('schema_candidate.sql',folder),'utf8');
 const late=await fs.readFile(new URL('schema_candidate_own_completion.sql',folder),'utf8');
 const gate=await fs.readFile(new URL('schema_candidate_queue.sql',folder),'utf8');
 const test=await fs.readFile(new URL('schema_candidate_queue_test.sql',folder),'utf8');
 await db.exec('begin;\n'+base+'\n'+late+'\n'+gate+'\n'+test+'\nrollback;');
 console.log('PASS #409 actual cross-account grouping and pre-collection return to queue');
 const preliminary=await db.exec(await fs.readFile(new URL('production_fingerprint.sql',folder),'utf8'));
 console.log('MULTILOJAS_BASELINE_BEFORE_RETURN '+JSON.stringify(preliminary.rows?.[0]?.inventory??preliminary[0]?.rows?.[0]?.inventory??null));
 const returned=await fs.readFile(new URL('schema_candidate_physical_return_test.sql',folder),'utf8');
 await db.exec('begin;\n'+base+'\n'+late+'\n'+gate+'\n'+returned+'\nrollback;');
 console.log('PASS #409 cross-account collected cancellation, physical return and no duplicate debit');
}

await db.exec(await fs.readFile(new URL('../../../docs/sql/courier-ready-own-orders-count-candidate.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('courier-ready-own-count-full-schema.test.sql',fixtureDirectory),'utf8'));
console.log('PASS #405 full-schema own-ready count, grouped orders and store authorization');
await db.exec(await fs.readFile(new URL('../../../docs/sql/courier-profile-photo-candidate.sql',import.meta.url),'utf8'));
await db.exec(await fs.readFile(new URL('courier-photo-privacy.test.sql',fixtureDirectory),'utf8'));
console.log('PASS #401 private photo policy, rate gate and order-scoped tracking in full schema with Storage fixture');
await db.close();
