BEGIN;
CREATE OR REPLACE FUNCTION public.pitacco_owner_99food_requests_v2()
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
BEGIN
 IF auth.uid() IS NULL OR public.pitacco_is_platform_owner() IS DISTINCT FROM TRUE THEN
  RAISE EXCEPTION 'Acesso restrito' USING ERRCODE='42501';
 END IF;
 RETURN (SELECT COALESCE(jsonb_agg(jsonb_build_object('id',c.id,'store_id',c.store_id,'external_shop_id',c.external_shop_id,'slot',c.slot,'state',c.state) ORDER BY c.created_at),'[]'::jsonb)
 FROM pitacco_private.marketplace_connections_v2 c WHERE c.provider='99food' AND c.environment='production' AND c.state='pending');
END;
$$;
REVOKE ALL ON FUNCTION public.pitacco_owner_99food_requests_v2() FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.pitacco_owner_99food_requests_v2() TO authenticated;
NOTIFY pgrst,'reload schema';
COMMIT;
