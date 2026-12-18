\set ON_ERROR_STOP on
-- Disposable fixture. Also executes the complete previous history regression.
\ir merchant-history-accounts-v2.postgres.sql
CREATE ROLE service_role;
CREATE SCHEMA pitacco_private;
CREATE TABLE pitacco_private.marketplace_connections_v2(id uuid PRIMARY KEY,store_id uuid,provider text,environment text,state text,external_shop_id text);
CREATE TABLE pitacco_private.marketplace_brand_current_v2(connection_id uuid,store_id uuid,provider text,environment text,revision uuid);
CREATE TABLE pitacco_private.marketplace_brand_revisions_v2(revision uuid,connection_id uuid,store_id uuid,provider text,environment text,name text);
CREATE TABLE pitacco_private.marketplace_order_identity_v2(order_id uuid);
CREATE TABLE pitacco_private.ifood_merchants(merchant_id uuid,store_id uuid,test_only boolean);
CREATE TABLE pitacco_private.ifood_order_links(order_id uuid,merchant_id uuid,external_id uuid);
CREATE TABLE pitacco_private.food99_production_admissions(order_id uuid,store_id uuid,provider_order_id text);
CREATE TABLE pitacco_private.marketplace_99food_scope_v2(connection_id uuid,store_id uuid,app_id text,app_shop_id text);
CREATE TABLE pitacco_private.food99_production_pilot(store_id uuid);
\ir ../docs/sql/merchant-history-legacy-attribution-v2.sql
\ir ../docs/sql/merchant-history-legacy-attribution-v2.sql
BEGIN;
INSERT INTO pitacco_private.marketplace_connections_v2 VALUES
 ('40000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001','99food','production','authorized','5764608224175853542'),
 ('40000000-0000-4000-8000-000000000002','20000000-0000-4000-8000-000000000001','ifood','production','authorized','60000000-0000-4000-8000-000000000001'),
 ('40000000-0000-4000-8000-000000000003','20000000-0000-4000-8000-000000000001','ifood','production','authorized','60000000-0000-4000-8000-000000000002'),
 ('40000000-0000-4000-8000-000000000004','20000000-0000-4000-8000-000000000002','ifood','production','authorized','60000000-0000-4000-8000-000000000003');
INSERT INTO pitacco_private.marketplace_brand_current_v2 SELECT id,store_id,provider,environment,id FROM pitacco_private.marketplace_connections_v2;
INSERT INTO pitacco_private.marketplace_brand_revisions_v2 SELECT id,id,store_id,provider,environment,'Conta atual '||right(id::text,1) FROM pitacco_private.marketplace_connections_v2;
INSERT INTO pitacco_private.food99_production_pilot VALUES ('20000000-0000-4000-8000-000000000001');
INSERT INTO pitacco_private.ifood_merchants SELECT external_shop_id::uuid,store_id,false FROM pitacco_private.marketplace_connections_v2 WHERE provider='ifood';
WITH base AS (
 SELECT '{"source":"99food","environment":"production","provider_sandbox":false,"is_test":false,"test":false,"provider_shop_id":"5764608224175853542","provider_app_id":"5764607618813790295","provider_app_shop_id":"8732707e-e0e4-47af-b930-3e7d2d9042b9"}'::jsonb AS r
), cases(n,source,r) AS (
 SELECT 1,'99food',r||'{"external_order_id":"101"}'::jsonb FROM base UNION ALL
 SELECT 2,'ifood','{}'::jsonb UNION ALL
 SELECT 3,'99food',r||'{"external_order_id":"103","provider_app_shop_id":"wrong"}'::jsonb FROM base UNION ALL
 SELECT 4,'99food',r||'{"external_order_id":"104"}'::jsonb FROM base UNION ALL
 SELECT 5,'99food',r||'{"external_order_id":"105","marketplace_identity":{"name":"inválida"}}'::jsonb FROM base UNION ALL
 SELECT 6,'99food',r||'{"external_order_id":"106","environment":"sandbox","provider_sandbox":true}'::jsonb FROM base UNION ALL
 SELECT 7,'ifood','{}'::jsonb UNION ALL
 SELECT 8,'ifood','{"ifood_test":true}'::jsonb UNION ALL
 SELECT 9,'99food',r||'{"external_order_id":"109","marketplace_connection_id":"40000000-0000-4000-8000-000000000001","marketplace_identity":{"connection_id":"40000000-0000-4000-8000-000000000001","provider":"99food","name":"Marca original"}}'::jsonb FROM base UNION ALL
 SELECT 10,'ifood','{}'::jsonb UNION ALL
 SELECT 11,'ifood','{}'::jsonb
)
INSERT INTO public.orders
 SELECT ('70000000-0000-4000-8000-'||lpad(n::text,12,'0'))::uuid,
 CASE WHEN n=11 THEN '20000000-0000-4000-8000-000000000002' ELSE '20000000-0000-4000-8000-000000000001' END::uuid,
 source,'cancelled','preparing',r||jsonb_build_object('display_number','legacy-'||n),'2026-12-19 18:00:00+00'::timestamptz+n*interval '1 second',null FROM cases;
INSERT INTO pitacco_private.food99_production_admissions
 SELECT id,store_id,receipt->>'external_order_id' FROM public.orders WHERE source='99food' AND receipt->>'external_order_id'<>'104';
INSERT INTO pitacco_private.ifood_order_links
 SELECT id,CASE WHEN right(id::text,1)='1' THEN '60000000-0000-4000-8000-000000000003' ELSE '60000000-0000-4000-8000-000000000001' END::uuid,id
 FROM public.orders WHERE source='ifood';
INSERT INTO pitacco_private.ifood_order_links VALUES
 ('70000000-0000-4000-8000-000000000007','60000000-0000-4000-8000-000000000002','70000000-0000-4000-8000-000000000007');
-- A missing receipt projection with an existing durable binding stays unresolved (repair belongs elsewhere).
INSERT INTO pitacco_private.marketplace_order_identity_v2 VALUES ('70000000-0000-4000-8000-000000000010');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000001',true);
DO $test$
DECLARE s uuid:='20000000-0000-4000-8000-000000000001'; v jsonb; n int;
BEGIN
 SELECT count(*) INTO n FROM public.pitacco_merchant_history_legacy_evidence_v2(s,'2026-12-19','2026-12-19');
 IF n<>2 THEN RAISE EXCEPTION 'Expected only two uniquely verified legacy accounts, got %',n; END IF;
 v:=public.pitacco_merchant_order_history_v2(s,'2026-12-19','2026-12-19');
 IF (v->>'total')::int<>10 OR jsonb_array_length(v->'accounts')<>2 THEN RAISE EXCEPTION 'History total or accounts changed unexpectedly: %',v->>'total'; END IF;
 SELECT count(*) INTO n FROM jsonb_array_elements(v->'rows') r
 WHERE r->'history_account'->>'evidence'='legacy_provider_link';
 IF n<>2 THEN RAISE EXCEPTION 'Legacy evidence not returned'; END IF;
 IF EXISTS(SELECT 1 FROM jsonb_array_elements(v->'rows') r
  WHERE r->'history_account'->>'evidence'='legacy_provider_link'
   AND (r->'order_data'->'receipt' ? 'marketplace_identity' OR r->'history_account'->>'name' NOT LIKE 'Conta atual %'))
 THEN RAISE EXCEPTION 'Historical receipt mutated or wrong label'; END IF;
 v:=public.pitacco_merchant_order_history_v2(s,'2026-12-19','2026-12-19','all','all','','40000000-0000-4000-8000-000000000001',0,50);
 IF (v->>'total')::int<>2 OR NOT EXISTS(SELECT 1 FROM jsonb_array_elements(v->'rows') r WHERE r->'order_data'->'receipt'->'marketplace_identity'->>'name'='Marca original' AND r->'history_account'='null'::jsonb)
 THEN RAISE EXCEPTION 'Original immutable snapshot / account filter regression'; END IF;
 v:=public.pitacco_merchant_order_history_v2(s,'2026-12-19','2026-12-19','all','all','','unidentified',0,50);
 IF (v->>'total')::int<>7 THEN RAISE EXCEPTION 'Unknown classification regression'; END IF;
 IF EXISTS(SELECT 1 FROM public.pitacco_merchant_history_legacy_evidence_v2('20000000-0000-4000-8000-000000000002','2026-12-19','2026-12-19'))
 OR has_function_privilege('anon','public.pitacco_merchant_history_legacy_evidence_v2(uuid,date,date)','EXECUTE')
 OR has_function_privilege('service_role','public.pitacco_merchant_history_legacy_evidence_v2(uuid,date,date)','EXECUTE')
 THEN RAISE EXCEPTION 'Legacy authorization guard failed'; END IF;
 PERFORM set_config('request.jwt.claim.sub','',true);
 IF EXISTS(SELECT 1 FROM public.pitacco_merchant_history_legacy_evidence_v2(s,'2026-12-19','2026-12-19'))
 THEN RAISE EXCEPTION 'Anonymous evidence'; END IF;
END $test$;
ROLLBACK;
\echo VERIFIED_HISTORICAL_ACCOUNT_ATTRIBUTION_PASS
