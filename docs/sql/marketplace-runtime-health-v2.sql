-- Owner-only diagnostic aggregates. Nothing changes provider operations.
BEGIN;
SET LOCAL lock_timeout='3s';
CREATE TABLE IF NOT EXISTS pitacco_private.marketplace_runtime_health_v2 (
 component text PRIMARY KEY CHECK(component IN ('intake','actions','logistics','finance','renewal','review_recovery','completion','scheduler','manifest','invitations','enrollment','activation','stage_sync')),
 state text NOT NULL CHECK(state IN ('scheduled','running','failed','inactive','not_confirmed','missing','unknown')),
 observed_at timestamptz NOT NULL
);
ALTER TABLE pitacco_private.marketplace_runtime_health_v2 ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON pitacco_private.marketplace_runtime_health_v2 FROM PUBLIC,anon,authenticated,service_role;

CREATE OR REPLACE FUNCTION pitacco_private.record_marketplace_runtime_health_v2(p_snapshot jsonb)
RETURNS boolean LANGUAGE plpgsql SECURITY INVOKER SET search_path='' AS $f$
DECLARE sampled timestamptz:=clock_timestamp();
BEGIN
 IF jsonb_typeof(p_snapshot) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Invalid health snapshot'; END IF;
 IF (SELECT count(*) FROM jsonb_object_keys(p_snapshot))<>13
 OR EXISTS(SELECT 1 FROM jsonb_each_text(p_snapshot) e WHERE e.key NOT IN ('intake','actions','logistics','finance','renewal','review_recovery','completion','scheduler','manifest','invitations','enrollment','activation','stage_sync') OR e.value IS NULL OR e.value NOT IN ('scheduled','running','failed','inactive','not_confirmed','missing','unknown'))
 THEN RAISE EXCEPTION 'Invalid health snapshot'; END IF;
 INSERT INTO pitacco_private.marketplace_runtime_health_v2(component,state,observed_at)
 SELECT key,value,sampled FROM jsonb_each_text(p_snapshot)
 ON CONFLICT(component) DO UPDATE SET state=excluded.state,observed_at=excluded.observed_at;
 RETURN true;
END $f$;
REVOKE ALL ON FUNCTION pitacco_private.record_marketplace_runtime_health_v2(jsonb) FROM PUBLIC,anon,authenticated,service_role;

CREATE OR REPLACE FUNCTION public.pitacco_owner_marketplace_runtime_health_v2()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $f$
DECLARE queued bigint; review bigint; waiting bigint;
BEGIN
 IF auth.uid() IS NULL OR public.pitacco_is_platform_owner() IS DISTINCT FROM true
 THEN RAISE EXCEPTION 'Acesso restrito' USING ERRCODE='42501'; END IF;
 -- Only unresolved recent 99Food production actions on non-terminal orders.
 SELECT count(*) FILTER(WHERE a.state='queued' AND a.created_at<now()-interval '2 minutes'),
 count(*) FILTER(WHERE a.state IN ('review','uncertain'))
 INTO queued,review
 FROM pitacco_private.food99_production_actions a
 JOIN public.orders o ON o.id=a.order_id AND o.store_id=a.store_id
 WHERE a.created_at>=now()-interval '24 hours'
 AND o.source='99food' AND o.status IN ('pending','accepted')
 AND o.receipt->>'environment'='production'
 AND o.receipt->>'provider_status' IN ('100','200','400','500')
 AND o.receipt->'provider_sandbox'='false'::jsonb
 AND o.receipt->'test'='false'::jsonb AND o.receipt->'is_test'='false'::jsonb;
 -- Same custody guard as the own-ready counter, narrowed to unassigned deliveries.
 SELECT count(DISTINCT o.id) INTO waiting FROM public.orders o
 JOIN public.deliveries d ON d.order_id=o.id AND d.store_id=o.store_id
 WHERE o.created_at>=now()-interval '24 hours'
 AND o.status='accepted' AND o.preparation_status='ready'
 AND coalesce(o.receipt->>'logistics','') NOT IN ('retirada','pickup','marketplace')
 AND coalesce(o.receipt->>'fulfillment','') NOT IN ('retirada','pickup')
 AND coalesce(o.receipt->>'environment','')<>'sandbox'
 AND coalesce(o.receipt->>'test','false')<>'true' AND coalesce(o.receipt->>'is_test','false')<>'true'
 AND d.logistics_provider='loja' AND d.status='pendente' AND d.courier_id IS NULL
 AND d.collected_at IS NULL AND d.capacity_released_at IS NULL AND d.batch_id IS NULL
 AND coalesce(d.external_delivery_status,'') NOT IN ('SHIPPING_REQUESTING','SHIPPING_SUBMITTED','SHIPPING_UNCERTAIN')
 AND NOT EXISTS(SELECT 1 FROM pitacco_private.own_delivery_returns r WHERE r.delivery_id=d.id)
 AND NOT EXISTS(SELECT 1 FROM public.deliveries x WHERE x.order_id=o.id AND x.store_id=o.store_id AND x.id<>d.id
    AND (x.status='entregue' OR (x.status<>'cancelada' AND x.collected_at IS NOT NULL)));
 RETURN jsonb_build_object('queried_at',now(),'queued_over_2m',queued,'review_or_uncertain',review,'own_ready_unassigned',waiting,
  'components',(SELECT jsonb_agg(jsonb_build_object('component',c.id,
    'state',CASE WHEN h.observed_at IS NULL OR h.observed_at<now()-interval '3 minutes' THEN 'not_confirmed' ELSE h.state END,
    'observed_at',h.observed_at) ORDER BY c.id)
   FROM unnest(ARRAY['intake','actions','logistics','finance','renewal','review_recovery','completion','scheduler','manifest','invitations','enrollment','activation','stage_sync']) c(id)
   LEFT JOIN pitacco_private.marketplace_runtime_health_v2 h ON h.component=c.id));
END $f$;
REVOKE ALL ON FUNCTION public.pitacco_owner_marketplace_runtime_health_v2() FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.pitacco_owner_marketplace_runtime_health_v2() TO authenticated;
NOTIFY pgrst,'reload schema';
COMMIT;
