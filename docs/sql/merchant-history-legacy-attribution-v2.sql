-- History v2: read-only verified legacy attribution. Existing receipts and operations stay intact.
-- Apply after the verified 99Food sandbox and production history patches.
-- No change to orders, deliveries, finance, receipts, permissions of v1, or the operational board.
BEGIN;
SET LOCAL lock_timeout='3s';
DO $guard$
DECLARE f text;
BEGIN
 f:=pg_get_functiondef('public.pitacco_merchant_order_history(uuid,date,date,text,text,text,integer)'::regprocedure);
 IF strpos(f,'legacy_sandbox_official_read')=0
 OR strpos(f,'provider_native_completion_confirmed_at')=0
 OR strpos(f,'provider_historical_recovery')=0
 OR strpos(f,'public.is_store_manager(p_store)')=0
 THEN RAISE EXCEPTION 'Install and verify the existing terminal-history patches first'; END IF;
END $guard$;
DO $v2guard$
DECLARE f text;
BEGIN
 f:=pg_get_functiondef('public.pitacco_merchant_order_history_v2(uuid,date,date,text,text,text,text,integer,integer)'::regprocedure);
 IF strpos(f,'SECURITY DEFINER')<>0 OR strpos(f,'legacy_sandbox_official_read')=0
 OR strpos(f,'provider_native_completion_confirmed_at')=0 OR strpos(f,'account_list AS')=0
 THEN RAISE EXCEPTION 'Expected verified history v2'; END IF;
END $v2guard$;
-- Historical account attribution is a read-only view, not a receipt or print snapshot.
-- Only a manager of the requested store may see minimal account metadata.
CREATE OR REPLACE FUNCTION public.pitacco_merchant_history_legacy_evidence_v2(
 p_store uuid,p_from date,p_to date
) RETURNS TABLE(order_id uuid,connection_id uuid,name text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $evidence$
WITH candidates AS (
 SELECT o.id AS order_id,c.id AS connection_id,b.name
 FROM public.orders o
 JOIN pitacco_private.marketplace_connections_v2 c ON c.store_id=o.store_id
   AND c.provider=o.source::text AND c.environment='production'
   AND c.state IN ('authorized','paused','retired')
 JOIN pitacco_private.marketplace_brand_current_v2 cur ON cur.connection_id=c.id
   AND cur.store_id=c.store_id AND cur.provider=c.provider AND cur.environment=c.environment
 JOIN pitacco_private.marketplace_brand_revisions_v2 b ON b.revision=cur.revision
   AND b.connection_id=c.id AND b.store_id=c.store_id AND b.provider=c.provider AND b.environment=c.environment
 WHERE auth.uid() IS NOT NULL AND public.is_store_manager(p_store)
 AND p_from IS NOT NULL AND p_to>=p_from AND p_to-p_from<=366
 AND o.store_id=p_store AND o.status IN ('accepted','cancelled','rejected')
 AND o.created_at >= (p_from::timestamp AT TIME ZONE 'America/Sao_Paulo')
 AND o.created_at < ((p_to+1)::timestamp AT TIME ZONE 'America/Sao_Paulo')
 -- Never overwrite or reinterpret even a malformed existing snapshot.
 AND NOT (o.receipt ? 'marketplace_connection_id' OR o.receipt ? 'marketplace_identity')
 AND NOT EXISTS(SELECT 1 FROM pitacco_private.marketplace_order_identity_v2 x WHERE x.order_id=o.id)
 AND coalesce(o.receipt->>'environment','production')='production'
 AND coalesce(o.receipt->>'is_test','false') IN ('false','0')
 AND coalesce(o.receipt->>'test','false') IN ('false','0')
 AND coalesce(o.receipt->>'test_only','false') IN ('false','0')
 AND coalesce(o.receipt->>'provider_sandbox','false') IN ('false','0')
 AND (
  (o.source='ifood' AND coalesce(o.receipt->>'ifood_test','false') IN ('false','0')
   AND (NOT (o.receipt ? 'merchant_id') OR o.receipt->>'merchant_id'=c.external_shop_id)
   AND EXISTS(SELECT 1 FROM pitacco_private.ifood_order_links l
     JOIN pitacco_private.ifood_merchants m ON m.merchant_id=l.merchant_id
     WHERE l.order_id=o.id AND l.merchant_id::text=c.external_shop_id
       AND m.store_id=o.store_id AND NOT m.test_only
       AND (NOT (o.receipt ? 'external_order_id') OR l.external_id::text=o.receipt->>'external_order_id')))
  OR
  (o.source='99food' AND o.receipt->>'source'='99food' AND o.receipt->>'environment'='production'
   AND o.receipt->'provider_sandbox'='false'::jsonb AND o.receipt->'is_test'='false'::jsonb
   AND o.receipt->'test'='false'::jsonb AND o.receipt->>'provider_shop_id'=c.external_shop_id
   AND nullif(o.receipt->>'external_order_id','') IS NOT NULL
   AND EXISTS(SELECT 1 FROM pitacco_private.food99_production_admissions a
     WHERE a.order_id=o.id AND a.store_id=o.store_id
       AND a.provider_order_id::text=o.receipt->>'external_order_id')
   AND (
    EXISTS(SELECT 1 FROM pitacco_private.marketplace_99food_scope_v2 s
      WHERE s.connection_id=c.id AND s.store_id=c.store_id
        AND s.app_id=o.receipt->>'provider_app_id' AND s.app_shop_id=o.receipt->>'provider_app_shop_id')
    OR (c.external_shop_id='5764608224175853542'
      AND o.receipt->>'provider_app_id'='5764607618813790295'
      AND o.receipt->>'provider_app_shop_id'='8732707e-e0e4-47af-b930-3e7d2d9042b9'
      AND EXISTS(SELECT 1 FROM pitacco_private.food99_production_pilot p WHERE p.store_id=o.store_id))
   ))
 )
), unique_candidate AS (
 SELECT c.*,count(*) OVER(PARTITION BY c.order_id) AS candidates FROM candidates c
)
SELECT c.order_id,c.connection_id,c.name FROM unique_candidate c WHERE c.candidates=1;
$evidence$;
REVOKE ALL ON FUNCTION public.pitacco_merchant_history_legacy_evidence_v2(uuid,date,date)
 FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.pitacco_merchant_history_legacy_evidence_v2(uuid,date,date) TO authenticated;

CREATE OR REPLACE FUNCTION public.pitacco_merchant_order_history_v2(
 p_store uuid,p_from date,p_to date,p_status text DEFAULT 'all',
 p_origin text DEFAULT 'all',p_query text DEFAULT '',p_account text DEFAULT 'all',
 p_offset integer DEFAULT 0,p_limit integer DEFAULT 50
) RETURNS jsonb
LANGUAGE sql STABLE SECURITY INVOKER SET search_path='' AS $history$
WITH access AS (
 SELECT coalesce(auth.uid() IS NOT NULL AND public.is_store_manager(p_store)
  AND p_from IS NOT NULL AND p_to>=p_from AND p_to-p_from<=366
  AND p_offset BETWEEN 0 AND 1000000 AND p_limit BETWEEN 1 AND 500
  AND p_status IN ('all','completed','cancelled','rejected')
  AND p_account IS NOT NULL AND (p_account IN ('all','unidentified') OR
    p_account ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'),false) AS ok
), legacy AS MATERIALIZED (
 SELECT e.* FROM public.pitacco_merchant_history_legacy_evidence_v2(p_store,p_from,p_to) e
 WHERE (SELECT ok FROM access)
), raw AS (
 SELECT o, d, CASE
 when o.status='rejected' then 'rejected'
 when o.status='cancelled' or d.status='cancelada' then 'cancelled'
 when d.status='entregue' then 'completed'
 when d.status='retirada' or o.receipt->>'ifood_status'='DISPATCHED' then 'delivery'
 when o.source='ifood' and o.receipt->>'ifood_status'='CONCLUDED' then 'completed'
 when d.id is null and o.source='99food' and o.preparation_status='completed'
 and o.receipt->>'environment'='sandbox' and o.receipt->'provider_sandbox'='true'::jsonb
 and o.receipt->'is_test'='true'::jsonb and o.receipt->'test'='true'::jsonb
 and o.receipt->>'logistics'='loja' and o.receipt->'provider_status'='600'::jsonb
 and o.receipt->>'provider_completion_evidence'='legacy_sandbox_official_read'
 and nullif(o.receipt->>'provider_external_completion_observed_at','') is not null then 'completed'
 when d.id is null and o.source='99food' and o.status='accepted' and o.preparation_status='completed'
 and o.receipt->>'environment'='production' and o.receipt->'provider_sandbox'='false'::jsonb
 and o.receipt->'is_test'='false'::jsonb and o.receipt->'test'='false'::jsonb
 and o.receipt->'provider_status'='600'::jsonb
 and (
  (o.receipt->>'logistics'='marketplace' and nullif(o.receipt->>'provider_native_completion_confirmed_at','') is not null)
  or (o.receipt->>'source'='99food' and o.receipt->'provider_historical_recovery'='true'::jsonb
      and o.receipt->>'logistics' in ('loja','marketplace'))
 ) then 'completed'
 when o.preparation_status='completed' then case when o.source='proprio' and o.receipt->>'logistics'='retirada' then 'completed' else 'ready' end
 when o.status='pending' then case when o.scheduled_release_at>now() then 'scheduled' else 'analysis' end
 when o.status='accepted' then case when o.preparation_status='ready' then 'ready' else 'preparing' end
 else 'historical' end AS stage,
 CASE WHEN o.source='proprio' AND coalesce(o.receipt->>'point_of_sale','false')='true' THEN 'balcao'
 WHEN o.source='proprio' THEN 'cardapio' ELSE o.source END AS origin,
 CASE WHEN o.source IN ('ifood','99food')
   AND jsonb_typeof(o.receipt->'marketplace_connection_id')='string'
   AND o.receipt->>'marketplace_connection_id' ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
   AND o.receipt->'marketplace_identity'->>'connection_id'=o.receipt->>'marketplace_connection_id'
   AND o.receipt->'marketplace_identity'->>'provider'=o.source
   AND jsonb_typeof(o.receipt->'marketplace_identity'->'name')='string'
   AND nullif(trim(o.receipt->'marketplace_identity'->>'name'),'') IS NOT NULL
   THEN o.receipt->>'marketplace_connection_id' ELSE la.connection_id::text END AS account_id,
 CASE WHEN la.connection_id IS NOT NULL THEN la.name ELSE trim(o.receipt->'marketplace_identity'->>'name') END AS brand_name,
 (la.connection_id IS NOT NULL) AS legacy_attribution
 FROM public.orders o LEFT JOIN public.deliveries d ON d.order_id=o.id AND d.store_id=o.store_id
 LEFT JOIN legacy la ON la.order_id=o.id
 WHERE (SELECT ok FROM access) AND o.store_id=p_store
 AND o.created_at >= (p_from::timestamp AT TIME ZONE 'America/Sao_Paulo')
 AND o.created_at < ((p_to+1)::timestamp AT TIME ZONE 'America/Sao_Paulo')
 AND (coalesce(trim(p_query),'')='' OR strpos(lower(concat_ws(' ',o.receipt->>'display_number',
 o.receipt->>'external_order_number',o.receipt->>'order_number',o.receipt->>'display_id',
 o.receipt->>'number',o.receipt->>'customer',o.receipt->>'phone',o.receipt->>'customer_phone')),
 lower(left(trim(p_query),100)))>0)
), terminal AS (
 -- Avoid counting multiple deliveries for the same order. Preserve terminal precedence.
 SELECT DISTINCT ON ((r.o).id) r.*
 FROM raw r WHERE r.stage IN ('completed','cancelled','rejected')
 ORDER BY (r.o).id,CASE r.stage WHEN 'rejected' THEN 0 WHEN 'cancelled' THEN 1 ELSE 2 END,(r.d).id NULLS LAST
), scoped AS (
 SELECT t.* FROM terminal t
 WHERE (p_status='all' OR t.stage=p_status OR (p_status='cancelled' AND t.stage='rejected'))
 AND (p_origin='all' OR t.origin=p_origin)
), matched AS (
 SELECT s.* FROM scoped s
 WHERE p_account='all' OR s.account_id=p_account OR
 (p_account='unidentified' AND (s.o).source IN ('ifood','99food') AND s.account_id IS NULL)
), account_list AS (
 SELECT DISTINCT ON (s.account_id) s.account_id, (s.o).source AS provider, s.brand_name
 FROM terminal s WHERE s.account_id IS NOT NULL
 ORDER BY s.account_id,(s.o).created_at DESC,(s.o).id DESC
), page AS (
 SELECT m.* FROM matched m ORDER BY (m.o).created_at DESC,(m.o).id DESC
 OFFSET greatest(0,coalesce(p_offset,0)) LIMIT least(500,greatest(1,coalesce(p_limit,50)))+1
)
SELECT CASE WHEN (SELECT ok FROM access) THEN jsonb_build_object(
 'total',(SELECT count(*) FROM matched),
 'accounts',coalesce((SELECT jsonb_agg(jsonb_build_object('connectionId',account_id,'provider',provider,'name',brand_name)
                                      ORDER BY provider,brand_name,account_id) FROM account_list),'[]'::jsonb),
 'has_unidentified',EXISTS(SELECT 1 FROM terminal s WHERE (s.o).source IN ('ifood','99food') AND s.account_id IS NULL),
 'rows',coalesce((SELECT jsonb_agg(jsonb_build_object(
  'order_data',to_jsonb(p.o),
  'delivery_data',CASE WHEN (p.d).id IS NOT NULL THEN to_jsonb(p.d) END,
  'order_stage',p.stage,
  'history_account',CASE WHEN p.legacy_attribution THEN jsonb_build_object('connectionId',p.account_id,'provider',(p.o).source,'name',p.brand_name,'evidence','legacy_provider_link') END,
  'reason',(SELECT left(a.details->>'reason',240) FROM public.operation_audit a
    WHERE a.store_id=p_store AND a.order_id=(p.o).id AND a.action IN
      ('order_cancelled','order_rejected','ifood_manual_cancel_requested')
    ORDER BY a.created_at DESC LIMIT 1)
 ) ORDER BY (p.o).created_at DESC,(p.o).id DESC) FROM page p),'[]'::jsonb)
 ) ELSE NULL END;
$history$;
REVOKE ALL ON FUNCTION public.pitacco_merchant_order_history_v2(uuid,date,date,text,text,text,text,integer,integer)
 FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.pitacco_merchant_order_history_v2(uuid,date,date,text,text,text,text,integer,integer)
 TO authenticated;
NOTIFY pgrst,'reload schema';
COMMIT;
