\set ON_ERROR_STOP on
-- Disposable CI database only, never run against production.
CREATE ROLE anon; CREATE ROLE authenticated; CREATE SCHEMA auth;
CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS $$ SELECT nullif(current_setting('request.jwt.claim.sub',true),'')::uuid $$;
CREATE FUNCTION public.is_store_manager(p_store uuid) RETURNS boolean LANGUAGE sql STABLE AS $$
 SELECT auth.uid()='10000000-0000-4000-8000-000000000001'::uuid AND p_store='20000000-0000-4000-8000-000000000001'::uuid $$;
CREATE TABLE public.orders(id uuid PRIMARY KEY,store_id uuid,source text,status text,preparation_status text,receipt jsonb,created_at timestamptz,scheduled_release_at timestamptz);
CREATE TABLE public.deliveries(id uuid PRIMARY KEY,order_id uuid,store_id uuid,status text);
CREATE TABLE public.operation_audit(store_id uuid,order_id uuid,action text,details jsonb,created_at timestamptz);
GRANT USAGE ON SCHEMA auth TO authenticated;
GRANT SELECT ON public.orders,public.deliveries,public.operation_audit TO authenticated;
\ir ../supabase/migrations/20261125223023_merchant_history_terminal_only.sql
\ir ../docs/sql/99food-sandbox-merchant-history.sql
\ir ../docs/sql/99food-production-merchant-history.sql
\ir ../docs/sql/99food-production-merchant-history.sql

BEGIN;
WITH base AS (SELECT '{"source":"99food","environment":"production","provider_sandbox":false,"is_test":false,"test":false,"provider_status":600,"logistics":"marketplace"}'::jsonb r),
cases(n,source,status,prep,receipt) AS (
 SELECT 1,'99food','accepted','completed',r||'{"provider_native_completion_confirmed_at":"2026-12-17T20:00:00Z"}'::jsonb FROM base UNION ALL
 SELECT 2,'99food','accepted','completed',r||'{"provider_historical_recovery":true,"logistics":"loja"}'::jsonb FROM base UNION ALL
 SELECT 3,'99food','accepted','completed',r||'{"provider_historical_recovery":true}'::jsonb FROM base UNION ALL
 SELECT 4,'99food','accepted','completed',r FROM base UNION ALL
 SELECT 5,'99food','accepted','completed',r||'{"provider_native_completion_confirmed_at":"2026-12-17T20:00:00Z","test":true}'::jsonb FROM base UNION ALL
 SELECT 6,'99food','accepted','ready',r||'{"provider_native_completion_confirmed_at":"2026-12-17T20:00:00Z"}'::jsonb FROM base UNION ALL
 SELECT 7,'99food','accepted','completed',r||'{"provider_native_completion_confirmed_at":"2026-12-17T20:00:00Z","provider_status":400}'::jsonb FROM base UNION ALL
 SELECT 8,'99food','accepted','completed',r||'{"provider_historical_recovery":true,"logistics":"loja"}'::jsonb FROM base UNION ALL
 SELECT 9,'99food','cancelled','completed',r||'{"provider_native_completion_confirmed_at":"2026-12-17T20:00:00Z"}'::jsonb FROM base UNION ALL
 SELECT 10,'99food','accepted','completed',r||'{"environment":"sandbox","provider_sandbox":true,"is_test":true,"test":true,"logistics":"loja","provider_completion_evidence":"legacy_sandbox_official_read","provider_external_completion_observed_at":"2026-12-17T20:00:00Z"}'::jsonb FROM base UNION ALL
 SELECT 11,'ifood','accepted','ready','{"ifood_status":"CONCLUDED"}'::jsonb UNION ALL
 SELECT 12,'99food','accepted','completed',r||'{"provider_native_completion_confirmed_at":"2026-12-17T20:00:00Z"}'::jsonb FROM base UNION ALL
 SELECT 13,'99food','accepted','completed',r||'{"provider_native_completion_confirmed_at":"2026-12-17T20:00:00Z","logistics":"loja"}'::jsonb FROM base UNION ALL
 SELECT 14,'99food','accepted','completed',r||'{"provider_historical_recovery":true,"source":"ifood"}'::jsonb FROM base
)
INSERT INTO public.orders
SELECT ('30000000-0000-4000-8000-'||lpad(n::text,12,'0'))::uuid,
 CASE WHEN n=12 THEN '20000000-0000-4000-8000-000000000002'::uuid ELSE '20000000-0000-4000-8000-000000000001'::uuid END,
 source,status,prep,receipt||jsonb_build_object('display_number','hist-'||n),'2026-12-17 16:00:00+00',null FROM cases;
INSERT INTO public.deliveries VALUES(gen_random_uuid(),'30000000-0000-4000-8000-000000000008','20000000-0000-4000-8000-000000000001','atribuida');
-- Additional day ensures the original 51-row lookahead and offset contract.
INSERT INTO public.orders SELECT gen_random_uuid(),'20000000-0000-4000-8000-000000000001','ifood','cancelled','preparing','{}','2026-12-16 16:00:00+00',null FROM generate_series(1,55);
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000001',true);
DO $test$
DECLARE s uuid:='20000000-0000-4000-8000-000000000001'; actual text[];
BEGIN
 SELECT array_agg(order_data->'receipt'->>'display_number' ORDER BY order_data->'receipt'->>'display_number') INTO actual
 FROM public.pitacco_merchant_order_history(s,'2026-12-17','2026-12-17','completed','99food','',0);
 IF actual IS DISTINCT FROM ARRAY['hist-1','hist-10','hist-2','hist-3']::text[] THEN RAISE EXCEPTION 'Unexpected terminal classification %',actual; END IF;
 IF (SELECT count(*) FROM public.pitacco_merchant_order_history(s,'2026-12-17','2026-12-17','cancelled','99food','',0))<>1 THEN RAISE EXCEPTION 'Cancellation precedence'; END IF;
 IF (SELECT count(*) FROM public.pitacco_merchant_order_history(s,'2026-12-17','2026-12-17','completed','ifood','',0))<>1 THEN RAISE EXCEPTION 'iFood regressions'; END IF;
 IF (SELECT count(*) FROM public.pitacco_merchant_order_history(s,'2026-12-17','2026-12-17','completed','99food','hist-2',0))<>1 THEN RAISE EXCEPTION 'Search regressions'; END IF;
 IF EXISTS(SELECT 1 FROM public.pitacco_merchant_order_history('20000000-0000-4000-8000-000000000002','2026-12-17','2026-12-17','all','all','',0)) THEN RAISE EXCEPTION 'Cross-store history'; END IF;
 IF (SELECT count(*) FROM public.pitacco_merchant_order_history(s,'2026-12-16','2026-12-16','all','all','',0))<>51 OR (SELECT count(*) FROM public.pitacco_merchant_order_history(s,'2026-12-16','2026-12-16','all','all','',50))<>5 THEN RAISE EXCEPTION 'Pagination changed'; END IF;
 IF has_function_privilege('anon','public.pitacco_merchant_order_history(uuid,date,date,text,text,text,integer)','EXECUTE') THEN RAISE EXCEPTION 'Anonymous grant'; END IF;
END $test$;
ROLLBACK;
\echo PRODUCTION_HISTORY_CLASSIFICATION_ACCEPTANCE_PASS
