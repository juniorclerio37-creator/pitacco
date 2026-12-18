-- Read-only immutable logo for an explicitly authorized local manual copy.
-- Does not create a print job, change an order, or open the private bucket.
BEGIN;
SET LOCAL lock_timeout='3s';
CREATE OR REPLACE FUNCTION public.pitacco_marketplace_order_logo_v2(p_store uuid,p_order uuid,p_connection uuid,p_revision uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $logo_read$
BEGIN
 IF auth.uid() IS NULL OR public.is_store_manager(p_store) IS DISTINCT FROM true
 THEN RAISE EXCEPTION 'Sem permissão' USING ERRCODE='42501'; END IF;
 RETURN (SELECT jsonb_build_object('sha256',r.logo_sha256,'mime',a.mime,'size_bytes',a.size_bytes)
 FROM public.orders o
 JOIN pitacco_private.marketplace_order_identity_v2 x
  ON x.order_id=o.id AND x.store_id=o.store_id AND x.provider=o.source
 JOIN pitacco_private.marketplace_brand_revisions_v2 r
  ON r.revision=x.brand_revision AND r.connection_id=x.connection_id AND r.store_id=x.store_id
  AND r.provider=x.provider AND r.environment=x.environment
 JOIN pitacco_private.marketplace_logo_assets_v2 a
  ON a.connection_id=x.connection_id AND a.store_id=x.store_id AND a.provider=x.provider
  AND a.environment=x.environment AND a.sha256=r.logo_sha256
 WHERE o.id=p_order AND o.store_id=p_store AND o.status='accepted' AND x.environment='production'
  AND x.connection_id=p_connection AND x.brand_revision=p_revision
  AND o.receipt->>'marketplace_connection_id'=p_connection::text
  AND o.receipt->'marketplace_identity'->>'connection_id'=p_connection::text
  AND o.receipt->'marketplace_identity'->>'provider'=x.provider
  AND o.receipt->'marketplace_identity'->>'logo_revision'=p_revision::text
  AND coalesce(o.receipt->>'environment','production')='production'
  AND coalesce(o.receipt->>'is_test','false') IN ('false','0')
  AND coalesce(o.receipt->>'test','false') IN ('false','0')
  AND coalesce(o.receipt->>'test_only','false') IN ('false','0')
  AND coalesce(o.receipt->>'provider_sandbox','false') IN ('false','0'));
END $logo_read$;
REVOKE ALL ON FUNCTION public.pitacco_marketplace_order_logo_v2(uuid,uuid,uuid,uuid) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.pitacco_marketplace_order_logo_v2(uuid,uuid,uuid,uuid) TO authenticated;
NOTIFY pgrst,'reload schema';
COMMIT;
