import { PGlite } from '@electric-sql/pglite';
import fs from 'node:fs/promises';
import {fileURLToPath} from 'node:url';
if(process.env.DATABASE_URL && !(process.env.GITHUB_ACTIONS==='true' && process.env.DATABASE_URL==='postgres://postgres:isolated-ci-password@localhost:5432/postgres'))throw Error('Livre rehearsal only supports an isolated CI PostgreSQL or in-memory PGlite.');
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

// Fixture bridges production-only catalogue and expiration definitions.
await db.exec(`
create table pitacco_private.flex_rate_history(id bigint generated always as identity,store_id uuid,catalog_revision text,effective_from date);
insert into pitacco_private.flex_rate_history(store_id,catalog_revision,effective_from) values(null,'2026-11-24-v4',current_date-1);
create function pitacco_private.flex_effective_catalog_revision(p_day date) returns text language sql stable set search_path='' as $$ select coalesce((select h.catalog_revision from pitacco_private.flex_rate_history h where h.store_id is null and h.catalog_revision is not null and h.effective_from<=p_day order by h.effective_from desc,h.id desc limit 1),(select s.revision from public.pitacco_plan_catalog_signal s where s.singleton)) $$;
create function public.pitacco_public_plan_offer() returns jsonb language sql stable security definer set search_path='' as $$ select jsonb_build_object('terms_version',v.revision,'plans',v.plans) from pitacco_private.plan_catalog_versions v where v.revision=pitacco_private.flex_effective_catalog_revision((now() at time zone 'America/Sao_Paulo')::date) $$;
create function public.pitacco_confirm_fixo_reselection(p_store uuid,p_contract uuid,p_plan text,p_terms text,p_reason text) returns uuid language plpgsql security definer set search_path='' as $$ begin return pitacco_private.reselect_after_unissued_fixo_expiration(p_store,p_contract,p_plan,p_terms,p_reason);end $$;
`);
await db.exec(await fs.readFile(new URL('../../../docs/sql/pitacco-livre-production-fixture.sql',import.meta.url),'utf8'));
// Update repository snapshot to production revision lookup shown in the VPS.
await db.exec(`
do $patch$ declare d text; begin
 select pg_get_functiondef('public.pitacco_register_store_plan(text,text,text,text)'::regprocedure) into d;
 execute replace(d,'select revision into rev from public.pitacco_plan_catalog_signal where singleton for share;','perform 1 from public.pitacco_plan_catalog_signal where singleton for share; rev:=pitacco_private.flex_effective_catalog_revision((now() at time zone ''America/Sao_Paulo'')::date);');
 select pg_get_functiondef('public.pitacco_request_plan_change(uuid,text,text)'::regprocedure) into d;
 execute replace(d,'where singleton and revision=p_terms for share','where singleton and pitacco_private.flex_effective_catalog_revision((now() at time zone ''America/Sao_Paulo'')::date)=p_terms for share');
end $patch$;
`);
await db.exec(await fs.readFile(new URL('../../../docs/sql/pitacco-livre-release-candidate.sql',import.meta.url),'utf8'));
console.log('PASS install Livre candidate in disposable database');
await db.exec(await fs.readFile(new URL('../../../docs/sql/pitacco-livre-release-candidate.test.sql',import.meta.url),'utf8'));
console.log('PASS Livre test');
await db.close();
