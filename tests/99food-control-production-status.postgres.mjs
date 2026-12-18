import {createRequire} from 'node:module';
import {readFileSync} from 'node:fs';
import assert from 'node:assert/strict';
const require=createRequire(new URL('../web/tests/backend/package.json',import.meta.url));
const {Client}=require('pg');
const source=process.env.DATABASE_URL;
if(!source)throw Error('DATABASE_URL required for isolated test');
const name='pitacco_99status_'+process.pid;
const admin=new Client({connectionString:source});
await admin.connect();
let db,created=false;
try{
 await admin.query('CREATE DATABASE '+name);created=true;
 const url=new URL(source);url.pathname='/'+name;
 db=new Client({connectionString:url.href});await db.connect();
 await db.query(`
 DO $$ BEGIN
  IF NOT EXISTS(SELECT 1 FROM pg_roles WHERE rolname='anon') THEN CREATE ROLE anon NOLOGIN; END IF;
  IF NOT EXISTS(SELECT 1 FROM pg_roles WHERE rolname='authenticated') THEN CREATE ROLE authenticated NOLOGIN; END IF;
  IF NOT EXISTS(SELECT 1 FROM pg_roles WHERE rolname='service_role') THEN CREATE ROLE service_role NOLOGIN; END IF;
 END $$;
 CREATE SCHEMA auth; CREATE SCHEMA pitacco_private;
 CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS $$SELECT nullif(current_setting('request.jwt.claim.sub',true),'')::uuid$$;
 CREATE FUNCTION public.pitacco_control_access() RETURNS jsonb LANGUAGE sql STABLE AS $$SELECT jsonb_build_object('owner',auth.uid()='10000000-0000-4000-8000-000000000001'::uuid)$$;
 CREATE TABLE pitacco_private.food99_production_pilot(store_id int,enabled boolean);
 CREATE TABLE pitacco_private.food99_production_admissions(store_id int,created_at timestamptz);
 CREATE TABLE pitacco_private.marketplace_connections_v2(id int,store_id int,provider text,environment text,state text);
 CREATE TABLE pitacco_private.marketplace_99food_scope_v2(connection_id int,store_id int,enabled boolean);
 CREATE TABLE pitacco_private.marketplace_99food_runtime_v2(connection_id int,admission_enabled boolean,native_enabled boolean,operational_admission_enabled boolean);
 CREATE TABLE pitacco_private.marketplace_99food_verified_activation_v2(connection_id int,store_id int);
 CREATE TABLE pitacco_private.marketplace_intake_rollout_v2(store_id int,provider text);
 INSERT INTO pitacco_private.food99_production_pilot VALUES(1,true),(2,false);
 INSERT INTO pitacco_private.food99_production_admissions VALUES(1,'2026-12-17T20:00:00Z'),(2,'2026-12-17T21:00:00Z');
 INSERT INTO pitacco_private.marketplace_connections_v2 VALUES(1,1,'99food','production','authorized'),(2,2,'99food','production','pending'),(3,3,'99food','sandbox','authorized'),(4,4,'99food','production','authorized');
 INSERT INTO pitacco_private.marketplace_99food_scope_v2 VALUES(1,1,true),(2,2,true),(3,3,true),(4,4,true);
 INSERT INTO pitacco_private.marketplace_99food_runtime_v2 VALUES(1,true,true,true),(2,true,true,true),(3,true,true,true),(4,true,true,false);
 INSERT INTO pitacco_private.marketplace_99food_verified_activation_v2 VALUES(1,1),(2,2),(3,3),(4,4);
 INSERT INTO pitacco_private.marketplace_intake_rollout_v2 VALUES(1,'99food'),(2,'ifood');
 `);
 const sql=readFileSync(new URL('../docs/sql/99food-control-production-status.sql',import.meta.url),'utf8');
 await db.query(sql);await db.query(sql);
 const call=async()=>Object.values((await db.query('SELECT public.pitacco_owner_99food_production_status()')).rows[0])[0];
 await assert.rejects(call,{code:'42501'});
 await db.query('SET ROLE authenticated');
 await db.query("SELECT set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000002',false)");
 await assert.rejects(call,{code:'42501'});
 await db.query("SELECT set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000001',false)");
 const row=await call();
 assert.equal(row.legacy_enabled,1);assert.equal(row.scoped_enabled,1);assert.equal(row.eligible_stores,1);
 assert.equal(Date.parse(row.last_legacy_admission),Date.parse('2026-12-17T20:00:00Z'));
 console.log('99FOOD_PRODUCTION_STATUS_READ_ONLY_OWNER_OK');
}finally{
 if(db)await db.end();
 if(created)await admin.query('DROP DATABASE '+name);
 await admin.end();
}
