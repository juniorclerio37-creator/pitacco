-- Run atomically, as postgres. Invite/approval rights remain unchanged.
SET LOCAL lock_timeout='5s';
SET LOCAL statement_timeout='60s';
SELECT pg_advisory_xact_lock(hashtextextended('pitacco-multilojas-stage1',0));
DO $pre$
BEGIN
 IF (SELECT count(*) FROM pg_constraint WHERE conname='multilojas_stage2_hold' AND convalidated)<>3
 OR EXISTS(SELECT 1 FROM pitacco_private.marketplace_intake_rollout_v2 WHERE enabled)
 OR pitacco_private.marketplace_99food_runtime_registry_v2() IS DISTINCT FROM '[]'::jsonb
 OR to_regprocedure('pitacco_private.ifood_approve_live_core_v2(uuid,uuid,uuid,text)') IS NULL
 THEN RAISE EXCEPTION 'STAGE4_HELD_BASELINE_REQUIRED'; END IF;
END $pre$;
-- Keep both 99Food holds and the prohibition on enabling its store rollout.
ALTER TABLE pitacco_private.marketplace_intake_rollout_v2 DROP CONSTRAINT multilojas_stage2_hold;
ALTER TABLE pitacco_private.marketplace_intake_rollout_v2 ADD CONSTRAINT multilojas_stage2_hold CHECK(provider='ifood' OR NOT enabled);
-- These are only preferences, not order or account history: deleting a store
-- must not be newly blocked just because it has dormant configuration.
ALTER TABLE pitacco_private.marketplace_intake_rollout_v2 DROP CONSTRAINT marketplace_intake_rollout_v2_store_id_fkey;
ALTER TABLE pitacco_private.marketplace_intake_rollout_v2 ADD CONSTRAINT marketplace_intake_rollout_v2_store_id_fkey
 FOREIGN KEY(store_id) REFERENCES public.stores(id) ON DELETE CASCADE;
CREATE FUNCTION pitacco_private.marketplace_prepare_store_auto_v2()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
BEGIN
 INSERT INTO pitacco_private.marketplace_intake_rollout_v2(store_id,provider,enabled)
 VALUES(NEW.id,'ifood',false),(NEW.id,'99food',false)
 ON CONFLICT(store_id,provider) DO NOTHING;
 RETURN NEW;
END $fn$;
REVOKE ALL ON FUNCTION pitacco_private.marketplace_prepare_store_auto_v2() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER zz_marketplace_prepare_store_auto_v2 AFTER INSERT ON public.stores
 FOR EACH ROW EXECUTE FUNCTION pitacco_private.marketplace_prepare_store_auto_v2();
INSERT INTO pitacco_private.marketplace_intake_rollout_v2(store_id,provider,enabled)
SELECT s.id,p.provider,false FROM public.stores s CROSS JOIN (VALUES('ifood'),('99food')) p(provider)
ON CONFLICT(store_id,provider) DO NOTHING;

CREATE FUNCTION pitacco_private.marketplace_enable_verified_ifood_v2(p_store uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY INVOKER SET search_path='' AS $fn$
BEGIN
 PERFORM 1 FROM public.stores WHERE id=p_store FOR UPDATE;
 IF NOT FOUND THEN RETURN false; END IF;
 -- Every enabled production merchant must already be tied to the exact
 -- authorized store and immutable brand. No test credential or unknown id.
 IF NOT EXISTS(SELECT 1 FROM pitacco_private.ifood_merchants m WHERE m.store_id=p_store AND m.enabled AND NOT m.test_only)
 OR EXISTS(
  SELECT 1 FROM pitacco_private.ifood_merchants m WHERE m.store_id=p_store AND m.enabled AND NOT m.test_only
  AND NOT EXISTS(
   SELECT 1 FROM pitacco_private.marketplace_connections_v2 c
   JOIN pitacco_private.marketplace_brand_current_v2 b ON b.connection_id=c.id
   WHERE c.store_id=p_store AND c.provider='ifood' AND c.environment='production'
     AND c.external_shop_id=m.merchant_id::text AND c.state='authorized'
  )
 ) THEN RETURN false; END IF;
 UPDATE pitacco_private.marketplace_intake_rollout_v2 SET enabled=true WHERE store_id=p_store AND provider='ifood';
 RETURN FOUND;
END $fn$;
REVOKE ALL ON FUNCTION pitacco_private.marketplace_enable_verified_ifood_v2(uuid) FROM PUBLIC,anon,authenticated,service_role;
-- The existing official approval wrapper runs the old approval and records
-- the verified merchant/brand. Enable rollout only after both have succeeded.
DO $patch$
DECLARE d text; old text:='perform pitacco_private.marketplace_register_ifood_v2(s,p_merchant,p_provider_name);';
BEGIN
 SELECT pg_get_functiondef('public.pitacco_ifood_central_approve(uuid,uuid,uuid,text)'::regprocedure) INTO d;
 IF strpos(d,old)=0 OR strpos(d,'pitacco_private.ifood_approve_live_core_v2')=0
 OR length(d)-length(replace(d,old,''))<>length(old)
 THEN RAISE EXCEPTION 'IFOOD_APPROVAL_BODY_CHANGED'; END IF;
 EXECUTE replace(d,old,old||E'\n   if not pitacco_private.marketplace_enable_verified_ifood_v2(s) then raise exception ''Cadastro iFood incompleto''; end if;');
END $patch$;
-- Existing production merchants were previously imported to stable slots;
-- do not manufacture missing accounts. Existing historical orders are untouched.
DO $existing$
DECLARE r record;
BEGIN
 FOR r IN SELECT DISTINCT store_id FROM pitacco_private.ifood_merchants WHERE enabled AND NOT test_only LOOP
  IF NOT pitacco_private.marketplace_enable_verified_ifood_v2(r.store_id)
  THEN RAISE EXCEPTION 'IFOOD_EXISTING_ACCOUNT_MAPPING_INCOMPLETE'; END IF;
 END LOOP;
END $existing$;
-- Authenticated manager/owner RPCs validate caller membership internally.
-- 99Food request only reserves a pending slot, not a credential or runtime.
GRANT EXECUTE ON FUNCTION public.pitacco_marketplace_accounts_v2(uuid,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.pitacco_marketplace_99food_request_v2(uuid,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.pitacco_marketplace_brand_edit_v2(uuid,uuid,uuid,text,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.pitacco_marketplace_account_report_v2(uuid,date,date) TO authenticated;
GRANT EXECUTE ON FUNCTION public.pitacco_owner_marketplace_diagnostics_v2(uuid,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.pitacco_driver_marketplace_brands_v2() TO authenticated;
DO $post$
BEGIN
 IF EXISTS(SELECT 1 FROM pitacco_private.marketplace_intake_rollout_v2 WHERE provider='99food' AND enabled)
 OR pitacco_private.marketplace_99food_runtime_registry_v2() IS DISTINCT FROM '[]'::jsonb
 OR (SELECT count(*) FROM pg_constraint WHERE conname='multilojas_stage2_hold' AND convalidated)<>3
 OR has_function_privilege('anon','public.pitacco_marketplace_99food_request_v2(uuid,text)','EXECUTE')
 OR has_function_privilege('authenticated','pitacco_private.marketplace_enable_verified_ifood_v2(uuid)','EXECUTE')
 THEN RAISE EXCEPTION 'STAGE4_AUTH_SCOPE_INVALID'; END IF;
END $post$;
SELECT 'IFOOD_AUTOMATIC_VERIFIED_ROLLOUT_AND_99FOOD_REQUESTS_READY' AS result;
