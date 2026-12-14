\set ON_ERROR_STOP on
BEGIN READ ONLY;
-- No order creation, status changes, or provider requests.
WITH sample AS (
 SELECT jsonb_build_object(
 'source','99food','environment','production','logistics','loja',
 'provider_app_id','5764607618813790295','provider_shop_id','5764608224175853542',
 'provider_app_shop_id','8732707e-e0e4-47af-b930-3e7d2d9042b9',
 'is_test',false,'test',false,'provider_sandbox',false,
 'provider_operational_verified',true,'provider_finance_state','unreconciled',
 'provider_payment_review',true,'provider_settlement_unverified',true,
 'subtotal',34.90,'discount',10.47,'total',null,'payment',null,
 'payment_status','unknown','payment_online',null,'collect_on_delivery',null,
 'payment_on_delivery',null,'amount_to_collect',null,
 'items',jsonb_build_array(jsonb_build_object('name','Synthetic item','quantity',1,'unit_price',34.90,'total',34.90))) AS r
)
SELECT 'UNRECONCILED_FINANCIAL_CONTRACT '||jsonb_build_object(
 'own_base',pitacco_private.commission_product_base_by_source('99food',r),
 'native_base',pitacco_private.commission_product_base_by_source('99food',r||jsonb_build_object('logistics','marketplace')),
 'payment_state',pitacco_private.courier_payment_details(r,NULL)->>'state',
 'payment_amount',pitacco_private.courier_payment_details(r,NULL)->'amount'
)::text FROM sample;

-- Return only routine identifiers and relevant risk flags, not source data.
WITH funcs AS (
 SELECT n.nspname AS schema,p.proname AS name,pg_get_function_identity_arguments(p.oid) AS args,lower(p.prosrc) AS body
 FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
 WHERE n.nspname IN ('public','pitacco_private') AND p.prokind='f'
), consumers AS (
 SELECT schema,name,args,
 body LIKE '%commission_product_base_by_source%' AS commission,
 body ~ 'sum\s*\([^;]{0,160}gross' AS sums_gross,
 body ~ 'coalesce\s*\([^;]{0,120}gross' AS gross_fallback,
 body LIKE '%courier_payment_details%' AS payment,
 body LIKE '%provider_finance_state%' AS finance_state,
 body LIKE '%provider_payment_review%' AS payment_review
 FROM funcs
 WHERE body LIKE '%commission_product_base_by_source%'
 OR (body LIKE '%orders%' AND (body ~ 'sum\s*\([^;]{0,160}gross' OR body LIKE '%courier_payment_details%'))
)
SELECT 'FINANCE_CONSUMER '||to_jsonb(consumers)::text FROM consumers
ORDER BY commission DESC,sums_gross DESC,schema,name,args;

SELECT 'ADMISSION_RUNTIME '||jsonb_build_object(
 'historical_posted',(SELECT count(*) FROM pitacco_private.food99_historical_recovery WHERE state='posted'),
 'operational_rpc_present',to_regprocedure('pitacco_private.food99_production_admit_operational(uuid,uuid,text,bigint,jsonb)') IS NOT NULL,
 'unknown_gross_supported',(SELECT is_nullable='YES' FROM information_schema.columns WHERE table_schema='public' AND table_name='orders' AND column_name='gross'),
 'operational_enabled',coalesce((SELECT (to_jsonb(p)->>'operational_admission_enabled')::boolean FROM pitacco_private.food99_production_pilot p WHERE store_id='8732707e-e0e4-47af-b930-3e7d2d9042b9'),false)
)::text;
ROLLBACK;
SELECT 'DIRECT_FINANCE_COMPATIBILITY_OK';
