\set ON_ERROR_STOP on
CREATE ROLE anon;CREATE ROLE authenticated;CREATE ROLE service_role;
CREATE SCHEMA auth;CREATE SCHEMA pitacco_private;
CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS $$ SELECT nullif(current_setting('request.jwt.claim.sub',true),'')::uuid $$;
CREATE FUNCTION public.pitacco_is_platform_owner() RETURNS boolean LANGUAGE sql STABLE AS $$ SELECT auth.uid()='10000000-0000-4000-8000-000000000001'::uuid $$;
CREATE TABLE public.orders(id int PRIMARY KEY,store_id int,source text,status text,preparation_status text,receipt jsonb,created_at timestamptz);
CREATE TABLE public.deliveries(id int PRIMARY KEY,order_id int,store_id int,status text,logistics_provider text,courier_id int,collected_at timestamptz,capacity_released_at timestamptz,batch_id int,external_delivery_status text);
CREATE TABLE pitacco_private.own_delivery_returns(delivery_id int);
CREATE TABLE pitacco_private.food99_production_actions(id int,order_id int,store_id int,state text,created_at timestamptz);
\ir ../docs/sql/marketplace-runtime-health-v2.sql
\ir ../docs/sql/marketplace-runtime-health-v2.sql
BEGIN;
SELECT pitacco_private.record_marketplace_runtime_health_v2('{"intake":"scheduled","actions":"failed","logistics":"scheduled","finance":"scheduled","renewal":"scheduled","review_recovery":"scheduled","completion":"scheduled","scheduler":"scheduled","manifest":"scheduled","invitations":"scheduled","enrollment":"scheduled","activation":"scheduled","stage_sync":"scheduled"}'::jsonb);
UPDATE pitacco_private.marketplace_runtime_health_v2 SET observed_at=now()-interval '5 minutes' WHERE component='finance';
WITH base AS (SELECT '{"environment":"production","provider_status":400,"provider_sandbox":false,"test":false,"is_test":false,"logistics":"loja"}'::jsonb r)
INSERT INTO public.orders SELECT n,1,'99food',CASE WHEN n=4 THEN 'cancelled' ELSE 'accepted' END,'ready',r,now()-interval '30 minutes' FROM generate_series(1,4) n CROSS JOIN base;
INSERT INTO public.deliveries VALUES(1,1,1,'pendente','loja',null,null,null,null,null),
 (2,2,1,'pendente','marketplace',null,null,null,null,null),
 (3,3,1,'pendente','loja',null,null,null,null,null);
INSERT INTO pitacco_private.own_delivery_returns VALUES(3);
INSERT INTO pitacco_private.food99_production_actions VALUES
 (1,1,1,'queued',now()-interval '3 minutes'),(2,2,1,'review',now()-interval '1 minute'),
 (3,3,1,'queued',now()-interval '1 minute'),(4,4,1,'review',now()-interval '3 minutes');
DO $$ BEGIN
 BEGIN PERFORM pitacco_private.record_marketplace_runtime_health_v2('{"invalid":"scheduled"}'); RAISE EXCEPTION 'Invalid payload accepted' USING ERRCODE='22000';
 EXCEPTION WHEN raise_exception THEN NULL; END;
 IF (SELECT count(*) FROM pitacco_private.marketplace_runtime_health_v2)<>13 THEN RAISE EXCEPTION 'Partial health snapshot'; END IF;
 IF has_function_privilege('authenticated','pitacco_private.record_marketplace_runtime_health_v2(jsonb)','EXECUTE') OR
 has_function_privilege('anon','public.pitacco_owner_marketplace_runtime_health_v2()','EXECUTE') OR
 has_table_privilege('authenticated','pitacco_private.marketplace_runtime_health_v2','SELECT') THEN RAISE EXCEPTION 'Unexpected grant'; END IF;
END $$;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000002',true);
DO $$ BEGIN
 BEGIN PERFORM public.pitacco_owner_marketplace_runtime_health_v2(); RAISE EXCEPTION 'Non-owner access granted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
SELECT set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000001',true);
DO $test$
DECLARE a jsonb:=public.pitacco_owner_marketplace_runtime_health_v2();
BEGIN
 IF (a->>'queued_over_2m')::int<>1 OR (a->>'review_or_uncertain')::int<>1 OR (a->>'own_ready_unassigned')::int<>1 OR jsonb_array_length(a->'components')<>13
 THEN RAISE EXCEPTION 'Aggregate counts wrong'; END IF;
 IF NOT EXISTS(SELECT 1 FROM jsonb_array_elements(a->'components') c WHERE c->>'component'='finance' AND c->>'state'='not_confirmed')
 OR NOT EXISTS(SELECT 1 FROM jsonb_array_elements(a->'components') c WHERE c->>'component'='actions' AND c->>'state'='failed')
 THEN RAISE EXCEPTION 'Stale or failed state hidden'; END IF;
END $test$;
ROLLBACK;
\echo MARKETPLACE_RUNTIME_HEALTH_V2_OWNER_OK
