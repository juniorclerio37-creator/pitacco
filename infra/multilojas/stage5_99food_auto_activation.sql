-- Replace the three temporary holds with exact, host-verified authorization gates.
-- Legacy pilot and existing iFood rollout are never modified.
SET LOCAL lock_timeout='5s';
SET LOCAL statement_timeout='60s';
SELECT pg_advisory_xact_lock(hashtextextended('pitacco-multilojas-stage1',0));
DO $pre$
BEGIN
 IF (SELECT count(*) FROM pg_constraint WHERE conname='multilojas_stage2_hold' AND convalidated)<>3
 OR pitacco_private.marketplace_99food_runtime_registry_v2() IS DISTINCT FROM '[]'::jsonb
 OR EXISTS(SELECT 1 FROM pitacco_private.marketplace_99food_scope_v2 WHERE enabled)
 OR EXISTS(SELECT 1 FROM pitacco_private.marketplace_intake_rollout_v2 WHERE provider='99food' AND enabled)
 OR to_regprocedure('pitacco_private.marketplace_prepare_store_auto_v2()') IS NULL
 THEN RAISE EXCEPTION 'STAGE5_BASELINE_REQUIRED'; END IF;
END $pre$;
CREATE TABLE pitacco_private.marketplace_99food_verified_activation_v2(
 connection_id uuid PRIMARY KEY REFERENCES pitacco_private.marketplace_99food_scope_v2(connection_id),
 store_id uuid NOT NULL,
 app_id text NOT NULL,
 app_shop_id text NOT NULL,
 shop_id text NOT NULL,
 verified_at timestamptz NOT NULL,
 activated_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
ALTER TABLE pitacco_private.marketplace_99food_verified_activation_v2 ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON pitacco_private.marketplace_99food_verified_activation_v2 FROM PUBLIC,anon,authenticated,service_role;
-- Even privileged ordinary runtime updates cannot enable a scope with no
-- explicit verified activation. Identity changes require separate enrollment.
CREATE FUNCTION pitacco_private.marketplace_99food_activation_guard_v2()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $guard$
BEGIN
 IF TG_TABLE_NAME='marketplace_99food_scope_v2' THEN
  IF NEW.enabled AND NOT EXISTS(
   SELECT 1 FROM pitacco_private.marketplace_99food_verified_activation_v2 v
   JOIN pitacco_private.marketplace_connections_v2 c ON c.id=v.connection_id
   WHERE v.connection_id=NEW.connection_id AND v.store_id=NEW.store_id
    AND v.app_id=NEW.app_id AND v.app_shop_id=NEW.app_shop_id
    AND v.shop_id=c.external_shop_id AND c.state='authorized'
    AND c.provider='99food' AND c.environment='production'
  ) THEN RAISE EXCEPTION '99FOOD_VERIFIED_ACTIVATION_REQUIRED'; END IF;
 ELSIF TG_TABLE_NAME='marketplace_99food_runtime_v2' THEN
  IF (NEW.admission_enabled OR NEW.native_enabled OR NEW.actions_enabled OR NEW.print_enabled
      OR NEW.delivery_enabled OR NEW.partner_enabled OR NEW.own_logistics_enabled)
  AND NOT EXISTS(
   SELECT 1 FROM pitacco_private.marketplace_99food_verified_activation_v2 v
   JOIN pitacco_private.marketplace_99food_scope_v2 s ON s.connection_id=v.connection_id
   JOIN pitacco_private.marketplace_connections_v2 c ON c.id=v.connection_id
   WHERE v.connection_id=NEW.connection_id AND v.store_id=s.store_id
    AND v.app_id=s.app_id AND v.app_shop_id=s.app_shop_id AND v.shop_id=c.external_shop_id
    AND c.provider='99food' AND c.environment='production'
  ) THEN RAISE EXCEPTION '99FOOD_VERIFIED_ACTIVATION_REQUIRED'; END IF;
 ELSIF TG_TABLE_NAME='marketplace_intake_rollout_v2' THEN
  IF NEW.provider='99food' AND NEW.enabled AND NOT EXISTS(
   SELECT 1 FROM pitacco_private.marketplace_99food_verified_activation_v2 v
   JOIN pitacco_private.marketplace_connections_v2 c ON c.id=v.connection_id
   JOIN pitacco_private.marketplace_99food_scope_v2 s ON s.connection_id=c.id
   WHERE v.store_id=NEW.store_id AND c.store_id=v.store_id AND c.state='authorized'
    AND c.external_shop_id=v.shop_id AND s.app_id=v.app_id AND s.app_shop_id=v.app_shop_id
  ) THEN RAISE EXCEPTION '99FOOD_VERIFIED_ACTIVATION_REQUIRED'; END IF;
 END IF;
 RETURN NEW;
END $guard$;
REVOKE ALL ON FUNCTION pitacco_private.marketplace_99food_activation_guard_v2() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER zz_99food_verified_scope_activation_v2 BEFORE INSERT OR UPDATE ON pitacco_private.marketplace_99food_scope_v2
 FOR EACH ROW EXECUTE FUNCTION pitacco_private.marketplace_99food_activation_guard_v2();
CREATE TRIGGER zz_99food_verified_runtime_activation_v2 BEFORE INSERT OR UPDATE ON pitacco_private.marketplace_99food_runtime_v2
 FOR EACH ROW EXECUTE FUNCTION pitacco_private.marketplace_99food_activation_guard_v2();
CREATE TRIGGER zz_99food_verified_rollout_activation_v2 BEFORE INSERT OR UPDATE ON pitacco_private.marketplace_intake_rollout_v2
 FOR EACH ROW EXECUTE FUNCTION pitacco_private.marketplace_99food_activation_guard_v2();
CREATE FUNCTION pitacco_private.marketplace_99food_activation_identity_v2()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $identity$
BEGIN
 IF (OLD.store_id,OLD.provider,OLD.environment,OLD.external_shop_id) IS DISTINCT FROM
    (NEW.store_id,NEW.provider,NEW.environment,NEW.external_shop_id)
 AND EXISTS(SELECT 1 FROM pitacco_private.marketplace_99food_verified_activation_v2 WHERE connection_id=OLD.id)
 THEN RAISE EXCEPTION '99FOOD_VERIFIED_IDENTITY_IMMUTABLE'; END IF;
 RETURN NEW;
END $identity$;
REVOKE ALL ON FUNCTION pitacco_private.marketplace_99food_activation_identity_v2() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER zz_99food_verified_activation_identity_v2 BEFORE UPDATE ON pitacco_private.marketplace_connections_v2
 FOR EACH ROW EXECUTE FUNCTION pitacco_private.marketplace_99food_activation_identity_v2();

-- Candidates must be explicitly registered, staged in the account vault,
-- and not previously activated. A pause/disable is never silently undone.
CREATE FUNCTION pitacco_private.marketplace_99food_activation_candidates_v2()
RETURNS jsonb LANGUAGE sql STABLE SECURITY INVOKER SET search_path='' AS $candidates$
 SELECT coalesce(jsonb_agg(jsonb_build_object('store_id',c.store_id,'connection_id',c.id,
   'app_id',s.app_id,'app_shop_id',s.app_shop_id,'shop_id',c.external_shop_id)
  ORDER BY c.created_at,c.id),'[]'::jsonb)
 FROM pitacco_private.marketplace_connections_v2 c
 JOIN pitacco_private.marketplace_99food_scope_v2 s ON s.connection_id=c.id AND s.store_id=c.store_id
 JOIN pitacco_private.marketplace_99food_runtime_v2 rt ON rt.connection_id=c.id
 JOIN pitacco_private.marketplace_brand_current_v2 b ON b.connection_id=c.id
 WHERE c.provider='99food' AND c.environment='production' AND c.state='authorized'
 AND c.external_shop_id<>'5764608224175853542' AND NOT s.enabled
 AND NOT (rt.admission_enabled OR rt.native_enabled OR rt.actions_enabled OR rt.print_enabled OR rt.delivery_enabled OR rt.partner_enabled OR rt.own_logistics_enabled)
 AND NOT EXISTS(SELECT 1 FROM pitacco_private.marketplace_99food_verified_activation_v2 v WHERE v.connection_id=c.id);
$candidates$;
REVOKE ALL ON FUNCTION pitacco_private.marketplace_99food_activation_candidates_v2() FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION pitacco_private.marketplace_99food_activate_verified_v2(
 p_connection uuid,p_store uuid,p_app text,p_app_shop text,p_shop text,p_observed bigint
) RETURNS jsonb LANGUAGE plpgsql SECURITY INVOKER SET search_path='' AS $activate$
DECLARE r record;
BEGIN
 IF p_observed IS NULL OR p_observed NOT BETWEEN floor(extract(epoch FROM clock_timestamp()))::bigint-30 AND floor(extract(epoch FROM clock_timestamp()))::bigint+5
 OR p_shop='5764608224175853542' OR (p_app,p_app_shop)=('5764607618813790295','8732707e-e0e4-47af-b930-3e7d2d9042b9')
 THEN RAISE EXCEPTION '99FOOD_ACTIVATION_EVIDENCE_INVALID'; END IF;
 PERFORM 1 FROM public.stores WHERE id=p_store FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION '99FOOD_ACTIVATION_STORE'; END IF;
 SELECT c.id,s.enabled,rt.admission_enabled,rt.native_enabled,rt.actions_enabled,rt.print_enabled,
  rt.delivery_enabled,rt.partner_enabled,rt.own_logistics_enabled
 INTO r FROM pitacco_private.marketplace_connections_v2 c
 JOIN pitacco_private.marketplace_99food_scope_v2 s ON s.connection_id=c.id AND s.store_id=c.store_id
 JOIN pitacco_private.marketplace_99food_runtime_v2 rt ON rt.connection_id=c.id
 JOIN pitacco_private.marketplace_brand_current_v2 b ON b.connection_id=c.id
 WHERE c.id=p_connection AND c.store_id=p_store AND c.provider='99food' AND c.environment='production'
  AND c.state='authorized' AND c.external_shop_id=p_shop AND s.app_id=p_app AND s.app_shop_id=p_app_shop
 FOR UPDATE OF c,s,rt;
 IF NOT FOUND THEN RAISE EXCEPTION '99FOOD_ACTIVATION_SCOPE'; END IF;
 IF EXISTS(SELECT 1 FROM pitacco_private.marketplace_99food_verified_activation_v2 WHERE connection_id=p_connection)
 THEN RETURN jsonb_build_object('status','already_verified'); END IF;
 IF r.enabled OR r.admission_enabled OR r.native_enabled OR r.actions_enabled OR r.print_enabled OR r.delivery_enabled OR r.partner_enabled OR r.own_logistics_enabled
 THEN RAISE EXCEPTION '99FOOD_ACTIVATION_STATE'; END IF;
 INSERT INTO pitacco_private.marketplace_99food_verified_activation_v2(connection_id,store_id,app_id,app_shop_id,shop_id,verified_at)
 VALUES(p_connection,p_store,p_app,p_app_shop,p_shop,to_timestamp(p_observed));
 UPDATE pitacco_private.marketplace_99food_scope_v2 SET enabled=true WHERE connection_id=p_connection;
 UPDATE pitacco_private.marketplace_99food_runtime_v2 SET admission_enabled=true,native_enabled=true,actions_enabled=true,
  print_enabled=true,delivery_enabled=true,partner_enabled=true,own_logistics_enabled=true,operational_admission_enabled=true
 WHERE connection_id=p_connection;
 UPDATE pitacco_private.marketplace_intake_rollout_v2 SET enabled=true WHERE store_id=p_store AND provider='99food';
 IF NOT FOUND OR NOT pitacco_private.marketplace_99food_admission_ready_v2(p_connection,p_store)
 THEN RAISE EXCEPTION '99FOOD_ACTIVATION_NOT_CONFIRMED'; END IF;
 RETURN jsonb_build_object('status','activated');
END $activate$;
REVOKE ALL ON FUNCTION pitacco_private.marketplace_99food_activate_verified_v2(uuid,uuid,text,text,text,bigint) FROM PUBLIC,anon,authenticated,service_role;
-- Replace holds only after the new guarded paths and restricted RPC exist.
ALTER TABLE pitacco_private.marketplace_intake_rollout_v2 DROP CONSTRAINT multilojas_stage2_hold;
ALTER TABLE pitacco_private.marketplace_99food_scope_v2 DROP CONSTRAINT multilojas_stage2_hold;
ALTER TABLE pitacco_private.marketplace_99food_runtime_v2 DROP CONSTRAINT multilojas_stage2_hold;
DO $post$
BEGIN
 IF pitacco_private.marketplace_99food_runtime_registry_v2() IS DISTINCT FROM '[]'::jsonb
 OR EXISTS(SELECT 1 FROM pitacco_private.marketplace_99food_verified_activation_v2)
 OR has_function_privilege('authenticated','pitacco_private.marketplace_99food_activate_verified_v2(uuid,uuid,text,text,text,bigint)','EXECUTE')
 OR has_function_privilege('service_role','pitacco_private.marketplace_99food_activate_verified_v2(uuid,uuid,text,text,text,bigint)','EXECUTE')
 THEN RAISE EXCEPTION '99FOOD_ACTIVATION_GUARDS_INVALID'; END IF;
END $post$;
SELECT '99FOOD_AUTO_ACTIVATION_GUARDED_READY' AS result;
