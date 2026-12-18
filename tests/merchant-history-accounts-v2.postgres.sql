\set ON_ERROR_STOP on
-- Disposable PostgreSQL test only. Reuse the validated v1 fixture/schema.
\ir 99food-production-merchant-history.postgres.sql
\ir ../docs/sql/merchant-history-accounts-v2.sql
\ir ../docs/sql/merchant-history-accounts-v2.sql
BEGIN;
WITH rows AS (
 SELECT n, CASE WHEN n<=50 THEN '40000000-0000-4000-8000-000000000001' ELSE '40000000-0000-4000-8000-000000000002' END AS connection,
 CASE WHEN n<=50 THEN 'Marca A' ELSE 'Marca B' END AS name
 FROM generate_series(1,75) n
)
INSERT INTO public.orders
SELECT ('50000000-0000-4000-8000-'||lpad(n::text,12,'0'))::uuid,
 '20000000-0000-4000-8000-000000000001','99food','accepted','completed',
 '{"source":"99food","environment":"production","provider_sandbox":false,"is_test":false,"test":false,"provider_status":600,"logistics":"marketplace"}'::jsonb
 || CASE WHEN n<=72 THEN '{"provider_native_completion_confirmed_at":"2026-12-17T20:00:00Z"}'::jsonb ELSE '{"provider_historical_recovery":true}'::jsonb END
 || jsonb_build_object('display_number','history-'||n,'marketplace_connection_id',connection,'marketplace_identity',jsonb_build_object('connection_id',connection,'provider','99food','name',name)),
 '2026-12-17 16:00:00+00'::timestamptz + n*interval '1 second',null FROM rows;

INSERT INTO public.orders VALUES
 ('50000000-0000-4000-8000-000000000076','20000000-0000-4000-8000-000000000001','99food','cancelled','preparing','{"marketplace_connection_id":"40000000-0000-4000-8000-000000000001","marketplace_identity":{"connection_id":"40000000-0000-4000-8000-000000000001","provider":"99food","name":"Marca A"},"display_number":"cancelado-a"}','2026-12-17 17:00:00+00',null),
 ('50000000-0000-4000-8000-000000000077','20000000-0000-4000-8000-000000000001','ifood','accepted','ready','{"ifood_status":"CONCLUDED","marketplace_connection_id":"40000000-0000-4000-8000-000000000003","marketplace_identity":{"connection_id":"40000000-0000-4000-8000-000000000003","provider":"ifood","name":"Marca C"}}','2026-12-17 18:00:00+00',null),
 ('50000000-0000-4000-8000-000000000078','20000000-0000-4000-8000-000000000001','proprio','accepted','completed','{"logistics":"retirada"}','2026-12-17 19:00:00+00',null),
 -- A legitimate completion with a mismatched snapshot must not be assigned to a different account.
 ('50000000-0000-4000-8000-000000000079','20000000-0000-4000-8000-000000000001','99food','accepted','completed','{"source":"99food","environment":"production","provider_sandbox":false,"is_test":false,"test":false,"provider_status":600,"logistics":"marketplace","provider_native_completion_confirmed_at":"2026-12-17T20:00:00Z","marketplace_connection_id":"40000000-0000-4000-8000-000000000001","marketplace_identity":{"connection_id":"40000000-0000-4000-8000-000000000002","provider":"99food","name":"Marca inválida"}}','2026-12-17 20:00:00+00',null),
 ('50000000-0000-4000-8000-000000000080','20000000-0000-4000-8000-000000000001','99food','accepted','completed','{"source":"99food","environment":"production","provider_sandbox":false,"is_test":false,"test":false,"provider_status":600,"logistics":"marketplace"}','2026-12-17 21:00:00+00',null),
 ('50000000-0000-4000-8000-000000000081','20000000-0000-4000-8000-000000000002','ifood','accepted','ready','{"ifood_status":"CONCLUDED","marketplace_connection_id":"40000000-0000-4000-8000-000000000004","marketplace_identity":{"connection_id":"40000000-0000-4000-8000-000000000004","provider":"ifood","name":"Outra loja"}}','2026-12-17 22:00:00+00',null);

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000001',true);
DO $test$
DECLARE s uuid:='20000000-0000-4000-8000-000000000001';
 a text:='40000000-0000-4000-8000-000000000001';
 b text:='40000000-0000-4000-8000-000000000002';
 v jsonb; w jsonb; old_count bigint;
BEGIN
 v:=public.pitacco_merchant_order_history_v2(s,'2026-12-17','2026-12-17');
 IF v IS NULL OR (v->>'total')::int<>79 OR jsonb_array_length(v->'rows')<>51
 OR jsonb_array_length(v->'accounts')<>3 OR v->'has_unidentified'<>'true'::jsonb
 THEN RAISE EXCEPTION 'Initial page/count/account list mismatch'; END IF;
 w:=public.pitacco_merchant_order_history_v2(s,'2026-12-17','2026-12-17','all','all','','all',50,50);
 IF (w->>'total')::int<>79 OR jsonb_array_length(w->'rows')<>29
 OR v->'rows'->50->'order_data'->>'id' IS DISTINCT FROM w->'rows'->0->'order_data'->>'id'
 THEN RAISE EXCEPTION 'Pagination/lookahead mismatch'; END IF;
 SELECT count(DISTINCT q.order_data->>'id') INTO old_count FROM generate_series(0,100,50) g(n)
 CROSS JOIN LATERAL public.pitacco_merchant_order_history(s,'2026-12-17','2026-12-17','all','all','',g.n) q;
 IF old_count<>79 THEN RAISE EXCEPTION 'v1 parity failed'; END IF;
 v:=public.pitacco_merchant_order_history_v2(s,'2026-12-17','2026-12-17','all','99food','',a,0,50);
 IF (v->>'total')::int<>51 OR jsonb_array_length(v->'rows')<>51 THEN RAISE EXCEPTION 'Brand A count'; END IF;
 v:=public.pitacco_merchant_order_history_v2(s,'2026-12-17','2026-12-17','completed','99food','',b,0,50);
 IF (v->>'total')::int<>25 THEN RAISE EXCEPTION 'Brand B completion and reconciliation'; END IF;
 v:=public.pitacco_merchant_order_history_v2(s,'2026-12-17','2026-12-17','all','all','','unidentified',0,50);
 IF (v->>'total')::int<>1 THEN RAISE EXCEPTION 'Unidentified account isolation'; END IF;
 v:=public.pitacco_merchant_order_history_v2(s,'2026-12-17','2026-12-17','cancelled','99food','cancelado-a',a,0,50);
 IF (v->>'total')::int<>1 THEN RAISE EXCEPTION 'Status/search regression'; END IF;
 v:=public.pitacco_merchant_order_history_v2(s,'2026-12-17','2026-12-17','all','all','','all',500,50);
 IF (v->>'total')::int<>79 OR jsonb_array_length(v->'rows')<>0 THEN RAISE EXCEPTION 'Empty page total lost'; END IF;
 IF public.pitacco_merchant_order_history_v2('20000000-0000-4000-8000-000000000002','2026-12-17','2026-12-17') IS NOT NULL
 OR public.pitacco_merchant_order_history_v2(s,'2026-12-17','2026-12-17','all','all','','invalid') IS NOT NULL
 OR public.pitacco_merchant_order_history_v2(s,'2025-01-01','2026-12-17') IS NOT NULL
 OR public.pitacco_merchant_order_history_v2(s,'2026-12-17','2026-12-17','all','all','','all',0,501) IS NOT NULL
 THEN RAISE EXCEPTION 'Scope/input guard failed'; END IF;
 IF has_function_privilege('anon','public.pitacco_merchant_order_history_v2(uuid,date,date,text,text,text,text,integer,integer)','EXECUTE')
 THEN RAISE EXCEPTION 'Anonymous grant'; END IF;
 PERFORM set_config('request.jwt.claim.sub','',true);
 IF public.pitacco_merchant_order_history_v2(s,'2026-12-17','2026-12-17') IS NOT NULL THEN RAISE EXCEPTION 'Unauthenticated access'; END IF;
END $test$;
ROLLBACK;
\echo MERCHANT_HISTORY_V2_ACCEPTANCE_PASS
