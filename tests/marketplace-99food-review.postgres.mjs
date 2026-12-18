import {createRequire} from 'node:module';
import {readFileSync} from 'node:fs';
import assert from 'node:assert/strict';
const require=createRequire(new URL('../web/tests/backend/package.json',import.meta.url));
const {Client}=require('pg');
const source=process.env.DATABASE_URL;
if(!source)throw Error('DATABASE_URL required for isolated test');
const name='pitacco_99review_'+process.pid;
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
 CREATE FUNCTION public.pitacco_is_platform_owner() RETURNS boolean LANGUAGE sql STABLE AS $$SELECT auth.uid()='10000000-0000-4000-8000-000000000001'::uuid$$;
 CREATE FUNCTION public.is_store_manager(p_store uuid) RETURNS boolean LANGUAGE sql STABLE AS $$SELECT auth.uid()='10000000-0000-4000-8000-000000000002'::uuid AND p_store='20000000-0000-4000-8000-000000000001'::uuid$$;
 CREATE TABLE pitacco_private.platform_owner(user_id uuid PRIMARY KEY); INSERT INTO pitacco_private.platform_owner VALUES ('10000000-0000-4000-8000-000000000001');
 CREATE TABLE pitacco_private.marketplace_connections_v2(id uuid PRIMARY KEY,store_id uuid,provider text,environment text,external_shop_id text,slot integer,state text,created_at timestamptz DEFAULT now());
 CREATE TABLE pitacco_private.marketplace_99food_scope_v2(connection_id uuid PRIMARY KEY,enabled boolean);
 CREATE TABLE pitacco_private.marketplace_99food_verified_activation_v2(connection_id uuid PRIMARY KEY);
 INSERT INTO pitacco_private.marketplace_connections_v2(id,store_id,provider,environment,external_shop_id,slot,state) VALUES
 ('30000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001','99food','production','101',1,'pending'),
 ('30000000-0000-4000-8000-000000000002','20000000-0000-4000-8000-000000000002','99food','production','102',1,'pending'),
 ('30000000-0000-4000-8000-000000000003','20000000-0000-4000-8000-000000000001','ifood','production','103',1,'pending'),
 ('30000000-0000-4000-8000-000000000004','20000000-0000-4000-8000-000000000001','99food','production','104',2,'authorized');
 `);
 const sql=readFileSync(new URL('../infra/multilojas/owner_99food_requests.sql',import.meta.url),'utf8');
 await db.query(sql);await db.query(sql); // deployment is repeatable
 const setUser=id=>db.query("SELECT set_config('request.jwt.claim.sub',$1,false)",[id]);
 const call=async(q,args=[])=>Object.values((await db.query(q,args)).rows[0])[0];
 const owner='10000000-0000-4000-8000-000000000001',manager='10000000-0000-4000-8000-000000000002',store='20000000-0000-4000-8000-000000000001',otherStore='20000000-0000-4000-8000-000000000002',id='30000000-0000-4000-8000-000000000001';
 const invite='https://merchant.99app.com/pt-BR/authorize?invite=fixture';
 const list='SELECT public.pitacco_owner_99food_requests_v2()';
 const review='SELECT public.pitacco_owner_99food_review_v2($1,$2,$3)';
 const merchant='SELECT public.pitacco_merchant_99food_review_v2($1)';
 await assert.rejects(()=>call(list),{code:'42501'});
 await db.query('SET ROLE authenticated');
 await setUser(manager);
 await assert.rejects(()=>call(list),{code:'42501'});
 await assert.rejects(()=>call(review,[id,'awaiting',invite]),{code:'42501'});
 await assert.rejects(()=>call(merchant,[otherStore]),{code:'42501'});
 assert.equal((await call(merchant,[store])).length,2);
 await assert.rejects(()=>db.query('SELECT * FROM pitacco_private.marketplace_99food_review_v2'),{code:'42501'});
 await setUser(owner);
 assert.equal((await call(list)).length,3);
 await assert.rejects(()=>call(review,[id,'awaiting','https://merchant.99app.com.evil.test/x']));
 await assert.rejects(()=>call(review,['30000000-0000-4000-8000-000000000003','awaiting',invite]));
 await assert.rejects(()=>call(review,['30000000-0000-4000-8000-000000000004','awaiting',invite]));
 assert.equal(await call(review,[id,'awaiting',invite]),true);
 await setUser(manager);
 let row=(await call(merchant,[store])).find(r=>r.id===id);
 assert.equal(row.authorization_url,invite);
 assert.equal(row.verified,false);
 await setUser(owner);
 assert.equal(await call(review,[id,'rejected',null]),true);
 await setUser(manager);
 row=(await call(merchant,[store])).find(r=>r.id===id);
 assert.equal(row.authorization_url,null);assert.equal(row.review_state,'rejected');
 await setUser(owner);
 const auto='SELECT public.pitacco_owner_99food_invite_v2($1)';
 assert.equal(await call(auto,[id]),true);
 assert.equal((await call(list)).find(r=>r.id===id).review_state,'generating');
 await assert.rejects(()=>call('SELECT pitacco_private.marketplace_99food_invite_claim_v2()'),{code:'42501'});
 await db.query('RESET ROLE');
 const claim=await call('SELECT pitacco_private.marketplace_99food_invite_claim_v2()');
 assert.equal(claim.connection_id,id);
 assert.equal(await call('SELECT pitacco_private.marketplace_99food_invite_claim_v2()'),null);
 const official='https://merchant.99app.com/pt-BR/manager/app-authorize?fixture=1';
 const finish='SELECT pitacco_private.marketplace_99food_invite_finish_v2($1,$2,$3,$4)';
 assert.equal(await call(finish,[id,claim.claim,official,new Date(Date.now()+86400000)]),true);
 await db.query('SET ROLE authenticated');await setUser(manager);
 assert.equal((await call(merchant,[store])).find(r=>r.id===id).authorization_url,official);
 await assert.rejects(()=>call(auto,[id]),{code:'42501'});
 await setUser(owner);await call(auto,[id]);
 await db.query('RESET ROLE');
 const claim2=await call('SELECT pitacco_private.marketplace_99food_invite_claim_v2()');
 await db.query('SET ROLE authenticated');await setUser(owner);await call(review,[id,'rejected',null]);
 await db.query('RESET ROLE');
 assert.equal(await call(finish,[id,claim2.claim,official,new Date(Date.now()+86400000)]),false);
 assert.equal(await call('SELECT state FROM pitacco_private.marketplace_connections_v2 WHERE id=$1',[id]),'pending');
 assert.equal(await call('SELECT count(*)::int FROM pitacco_private.marketplace_99food_verified_activation_v2'),0);
 assert.equal(await call('SELECT count(*)::int FROM pitacco_private.marketplace_99food_scope_v2'),0);
 console.log('99FOOD_REVIEW_OWNER_TENANT_LINK_REJECTION_NO_ACTIVATION_OK');
 // Real PostgreSQL queue and review-lock contract. Stub ONLY the already
 // independently tested held preparation function, never a provider response.
 await db.query(`
 CREATE TABLE public.stores(id uuid PRIMARY KEY);
 INSERT INTO public.stores VALUES ('20000000-0000-4000-8000-000000000001'),('20000000-0000-4000-8000-000000000002');
 CREATE FUNCTION pitacco_private.marketplace_99food_prepare_held_v2(p_store uuid,p_connection uuid,p_app text,p_app_shop text,p_shop text,p_name text)
 RETURNS uuid LANGUAGE plpgsql AS $held_fixture$ BEGIN
 UPDATE pitacco_private.marketplace_connections_v2 SET state='authorized' WHERE id=p_connection AND store_id=p_store;
 RETURN gen_random_uuid(); END; $held_fixture$;
 `);
 const enrollSql=readFileSync(new URL('../infra/multilojas/99food_auto_enrollment.sql',import.meta.url),'utf8');
 await db.query(enrollSql);await db.query(enrollSql);
 const enrollClaim='SELECT pitacco_private.marketplace_99food_enrollment_claim_v2()';
 const enrollPrepare='SELECT pitacco_private.marketplace_99food_prepare_reviewed_v2($1,$2,$3,$4,$5,$6,$7)';
 const enrollStatus='SELECT public.pitacco_owner_99food_enrollment_status_v2()';
 const app='5764607618813790295';
 await db.query('SET ROLE authenticated');await setUser(manager);
 await assert.rejects(()=>call(enrollStatus),{code:'42501'});
 await assert.rejects(()=>call(enrollClaim),{code:'42501'});
 await setUser(owner);assert.deepEqual(await call(enrollStatus),[]);
 await db.query('RESET ROLE');
 assert.equal(await call(enrollClaim),null); // rejected
 await db.query('SET ROLE authenticated');await setUser(owner);await call(review,[id,'awaiting',invite]);await db.query('RESET ROLE');
 const enrollment=await call(enrollClaim);assert.equal(enrollment.connection_id,id);
 assert.equal(enrollment.shop_id,'101');assert.equal(await call(enrollClaim),null);
 const args=[store,id,app,id,'101','Brand',enrollment.claim];
 await assert.rejects(()=>call(enrollPrepare,[store,id,app,'wrong','101','Brand',enrollment.claim]));
 await assert.rejects(()=>call(enrollPrepare,[otherStore,id,app,id,'101','Brand',enrollment.claim]));
 await db.query('SET ROLE authenticated');await setUser(owner);await call(review,[id,'rejected',null]);await db.query('RESET ROLE');
 await assert.rejects(()=>call(enrollPrepare,args));
 assert.equal(await call('SELECT state FROM pitacco_private.marketplace_connections_v2 WHERE id=$1',[id]),'pending');
 await db.query('SET ROLE authenticated');await setUser(owner);await call(review,[id,'awaiting',invite]);await db.query('RESET ROLE');
 const retry=await call(enrollClaim);assert.notEqual(retry.claim,enrollment.claim);
 await assert.rejects(()=>call(enrollPrepare,args));
 await db.query("UPDATE pitacco_private.marketplace_99food_enrollment_attempt_v2 SET checked_at=now()-interval '5 minutes' WHERE connection_id=$1",[id]);
 await assert.rejects(()=>call(enrollPrepare,[...args.slice(0,6),retry.claim]));
 await db.query("UPDATE pitacco_private.marketplace_99food_enrollment_attempt_v2 SET next_attempt_at=now()-interval '1 second' WHERE connection_id=$1",[id]);
 const fresh=await call(enrollClaim);assert.ok(fresh.claim);
 assert.ok(await call(enrollPrepare,[...args.slice(0,6),fresh.claim]));
 assert.equal(await call('SELECT state FROM pitacco_private.marketplace_connections_v2 WHERE id=$1',[id]),'authorized');
 assert.equal(await call(enrollClaim),null);
 assert.equal(await call('SELECT count(*)::int FROM pitacco_private.marketplace_99food_verified_activation_v2'),0);
 await db.query('SET ROLE authenticated');await setUser(owner);
 assert.equal((await call(enrollStatus))[0].result,'prepared');await db.query('RESET ROLE');
 console.log('99FOOD_ENROLLMENT_REVIEW_COOLDOWN_GUARD_NO_ACTIVATION_OK');

}finally{
 if(db)await db.end();
 if(created)await admin.query('DROP DATABASE '+name);
 await admin.end();
}

