\set ON_ERROR_STOP on
-- Rollback-only compatibility rehearsal. Never changes existing orders.
BEGIN;
SET LOCAL lock_timeout='2s';
SET LOCAL statement_timeout='15s';
CREATE TEMP TABLE food99_finance_guard_baseline ON COMMIT DROP AS
SELECT o.id, pitacco_private.commission_product_base_by_source(o.source,o.receipt) AS base
FROM public.orders o
WHERE o.source='99food'
AND o.receipt->>'environment'='production'
AND o.receipt->>'provider_finance_state' IS DISTINCT FROM 'unreconciled'
ORDER BY o.created_at DESC LIMIT 100;

DO $guard$
DECLARE
 d text;
 body text;
 marker constant text:='-- 99FOOD_UNRECONCILED_COMMISSION_GUARD_V1';
 patch constant text:=E'\n -- 99FOOD_UNRECONCILED_COMMISSION_GUARD_V1\n if p_source=''99food'' and p_receipt->>''environment''=''production'' and p_receipt->>''provider_finance_state''=''unreconciled'' then\n  return null;\n end if;\n';
 target regprocedure:='pitacco_private.commission_product_base_by_source(text,jsonb)'::regprocedure;
BEGIN
 SELECT pg_get_functiondef(p.oid),p.prosrc INTO STRICT d,body
 FROM pg_proc p JOIN pg_language l ON l.oid=p.prolang
 WHERE p.oid=target AND l.lanname='plpgsql'
 AND p.prorettype='bigint'::regtype
 AND p.proargnames[1]='p_source' AND p.proargnames[2]='p_receipt';
 IF strpos(body,marker)>0 THEN RETURN; END IF;
 IF body !~ '(?in)^[[:blank:]]*begin[[:blank:]]*$' THEN
  RAISE EXCEPTION 'COMMISSION_FUNCTION_BODY_CHANGED';
 END IF;
 -- Replace only the first top-level BEGIN line in the existing definition.
 -- The baseline assertions below verify unchanged settled-order results.
 d:=regexp_replace(d,'(?in)^[[:blank:]]*begin[[:blank:]]*$','begin'||patch);
 IF strpos(d,marker)=0 THEN RAISE EXCEPTION 'COMMISSION_PATCH_ANCHOR_MISSING'; END IF;
 EXECUTE d;
END $guard$;

DO $test$
DECLARE
 r jsonb:=jsonb_build_object('source','99food','environment','production',
 'logistics','loja','provider_finance_state','unreconciled',
 'provider_operational_verified',true,'provider_payment_review',true,
 'provider_settlement_unverified',true,'subtotal',34.90,'discount',10.47,
 'total',null,'payment',null,'payment_status','unknown',
 'amount_to_collect',null,'payment_online',null,
 'payment_on_delivery',null,'collect_on_delivery',null,
 'items',jsonb_build_array(jsonb_build_object('name','Synthetic item','quantity',1,'unit_price',34.90,'total',34.90)));
 v jsonb;
BEGIN
 IF pitacco_private.commission_product_base_by_source('99food',r) IS NOT NULL
 OR pitacco_private.commission_product_base_by_source('99food',r||jsonb_build_object('logistics','marketplace')) IS NOT NULL
 THEN RAISE EXCEPTION 'UNRECONCILED_COMMISSION_NOT_EXCLUDED'; END IF;
 IF EXISTS(SELECT 1 FROM pg_temp.food99_finance_guard_baseline b JOIN public.orders o ON o.id=b.id
 WHERE pitacco_private.commission_product_base_by_source(o.source,o.receipt) IS DISTINCT FROM b.base)
 THEN RAISE EXCEPTION 'VERIFIED_COMMISSION_REGRESSION'; END IF;
 v:=pitacco_private.courier_payment_details(r,NULL);
 IF v->>'state' IS DISTINCT FROM 'unknown'
 THEN RAISE EXCEPTION 'UNKNOWN_PAYMENT_NOT_BLOCKED'; END IF;
END $test$;
SELECT 'COMMISSION_GUARD_ROLLBACK_TEST '||jsonb_build_object(
 'unreconciled_own_base',pitacco_private.commission_product_base_by_source('99food','{"environment":"production","provider_finance_state":"unreconciled","logistics":"loja","subtotal":34.90,"discount":10.47}'::jsonb),
 'unreconciled_native_base',pitacco_private.commission_product_base_by_source('99food','{"environment":"production","provider_finance_state":"unreconciled","logistics":"marketplace","subtotal":34.90,"discount":10.47}'::jsonb),
 'verified_orders_unchanged',(SELECT count(*) FROM pg_temp.food99_finance_guard_baseline)
)::text;
ROLLBACK;

BEGIN READ ONLY;
-- The remaining consumer definitions decide how an unknown base is deferred,
-- rather than billed as zero or allowed to stop a whole weekly invoice.
SELECT 'FINANCE_CONTRACT '||jsonb_build_object(
 'function',n.nspname||'.'||p.proname,
 'definition',pg_get_functiondef(p.oid)
)::text
FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
WHERE n.nspname='pitacco_private' AND p.prokind='f'
AND p.proname IN ('flex_reviewed_local_base','courier_payment_details')
ORDER BY p.proname;
ROLLBACK;
SELECT 'DIRECT_COMMISSION_GUARD_REHEARSAL_OK';
