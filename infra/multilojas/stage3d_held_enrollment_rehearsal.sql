-- Candidate: host-only preparation of an already reserved, independently
-- provider-verified connection. Never enables admission or any worker.
-- In this rehearsal the three database holds remain installed.
DO $pre$
BEGIN
 IF current_setting('pitacco.multilojas_rehearsal',true) IS DISTINCT FROM 'isolated'
 OR (SELECT count(*) FROM pg_constraint WHERE conname='multilojas_stage2_hold' AND convalidated)<>3
 OR EXISTS(SELECT 1 FROM pitacco_private.marketplace_connections_v2)
 THEN RAISE EXCEPTION 'EMPTY_HELD_CLONE_REQUIRED'; END IF;
END $pre$;

CREATE FUNCTION pitacco_private.marketplace_99food_prepare_held_v2(
 p_store uuid,p_connection uuid,p_app text,p_app_shop text,p_shop text,p_name text
) RETURNS uuid LANGUAGE plpgsql SECURITY INVOKER SET search_path='' AS $held$
DECLARE c pitacco_private.marketplace_connections_v2%rowtype; rev uuid;
BEGIN
 IF p_store IS NULL OR p_connection IS NULL OR p_app IS NULL OR p_app_shop IS NULL OR p_shop IS NULL
 THEN RAISE EXCEPTION 'HELD_SCOPE_REQUIRED'; END IF;
 -- Never migrate the currently running legacy pilot implicitly.
 IF p_app='5764607618813790295' AND p_app_shop='8732707e-e0e4-47af-b930-3e7d2d9042b9'
 AND p_shop='5764608224175853542' THEN RAISE EXCEPTION 'LEGACY_CUTOVER_REQUIRED'; END IF;
 PERFORM 1 FROM public.stores WHERE id=p_store FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'HELD_STORE_UNAVAILABLE'; END IF;
 SELECT * INTO c FROM pitacco_private.marketplace_connections_v2
 WHERE id=p_connection AND store_id=p_store AND provider='99food'
 AND environment='production' AND external_shop_id=p_shop
 AND state IN ('pending','authorized') FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'HELD_CONNECTION_UNAVAILABLE'; END IF;
 IF EXISTS(SELECT 1 FROM pitacco_private.marketplace_99food_scope_v2 WHERE connection_id=c.id AND enabled)
 OR EXISTS(SELECT 1 FROM pitacco_private.marketplace_99food_runtime_v2 WHERE connection_id=c.id
  AND (admission_enabled OR native_enabled OR actions_enabled OR print_enabled OR delivery_enabled OR partner_enabled OR own_logistics_enabled))
 THEN RAISE EXCEPTION 'ACTIVE_CONNECTION_NOT_STAGEABLE'; END IF;
 rev:=pitacco_private.marketplace_99food_stage_verified_v2(p_store,p_connection,p_app,p_app_shop,p_shop,p_name);
 INSERT INTO pitacco_private.marketplace_intake_rollout_v2(store_id,provider,enabled)
 VALUES(p_store,'99food',false) ON CONFLICT(store_id,provider) DO NOTHING;
 INSERT INTO pitacco_private.marketplace_99food_runtime_v2
 (connection_id,admission_enabled,native_enabled,actions_enabled,print_enabled,delivery_enabled,partner_enabled,own_logistics_enabled)
 VALUES(c.id,false,false,false,false,false,false,false) ON CONFLICT(connection_id) DO NOTHING;
 RETURN rev;
END $held$;
REVOKE ALL ON FUNCTION pitacco_private.marketplace_99food_prepare_held_v2(uuid,uuid,text,text,text,text) FROM PUBLIC,anon,authenticated,service_role;

DO $fixture$
DECLARE s uuid:=gen_random_uuid(); other_store uuid:=gen_random_uuid(); c uuid; rev uuid; i int; cut timestamptz;
BEGIN
 INSERT INTO public.stores(id,name) VALUES(s,'Synthetic enrollment'),(other_store,'Synthetic other');
 FOR i IN 1..3 LOOP
  INSERT INTO pitacco_private.marketplace_connections_v2(store_id,provider,environment,external_shop_id,slot)
  VALUES(s,'99food','production',(9000000000000090000+i)::text,i) RETURNING id INTO c;
  rev:=pitacco_private.marketplace_99food_prepare_held_v2(s,c,'9000000000000080000','synthetic-'||i,(9000000000000090000+i)::text,'Marca '||i);
  ASSERT rev IS NOT NULL;
  SELECT cutover_at INTO STRICT cut FROM pitacco_private.marketplace_99food_runtime_v2 WHERE connection_id=c;
  ASSERT pitacco_private.marketplace_99food_prepare_held_v2(s,c,'9000000000000080000','synthetic-'||i,(9000000000000090000+i)::text,'Retry')=rev;
  ASSERT (SELECT cutover_at=cut AND NOT admission_enabled AND NOT native_enabled AND NOT actions_enabled AND NOT print_enabled AND NOT delivery_enabled AND NOT partner_enabled AND NOT own_logistics_enabled FROM pitacco_private.marketplace_99food_runtime_v2 WHERE connection_id=c);
  ASSERT NOT pitacco_private.marketplace_99food_admission_ready_v2(c,s);
  BEGIN
   PERFORM pitacco_private.marketplace_99food_prepare_held_v2(other_store,c,'9000000000000080000','synthetic-'||i,(9000000000000090000+i)::text,'Wrong store');
   RAISE EXCEPTION 'CROSS_STORE_ACCEPTED';
  EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'HELD_CONNECTION_UNAVAILABLE' THEN RAISE; END IF; END;
  BEGIN
   PERFORM pitacco_private.marketplace_99food_prepare_held_v2(s,c,'9000000000000080000','wrong-binding',(9000000000000090000+i)::text,'Wrong binding');
   RAISE EXCEPTION 'CROSS_SCOPE_ACCEPTED';
  EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Autorização 99Food conflitante' THEN RAISE; END IF; END;
  RAISE NOTICE 'CONTA_%_PREPARACAO_BLOQUEADA_IDEMPOTENTE_OK',i;
 END LOOP;
 ASSERT (SELECT count(*)=3 FROM pitacco_private.marketplace_99food_runtime_v2);
 ASSERT (SELECT count(*)=3 FROM pitacco_private.marketplace_99food_scope_v2 WHERE NOT enabled);
 ASSERT NOT EXISTS(SELECT 1 FROM pitacco_private.marketplace_intake_rollout_v2 WHERE enabled);
 ASSERT pitacco_private.marketplace_99food_runtime_registry_v2()='[]'::jsonb;
 ASSERT NOT has_function_privilege('authenticated','pitacco_private.marketplace_99food_prepare_held_v2(uuid,uuid,text,text,text,text)','EXECUTE');
 ASSERT NOT has_function_privilege('service_role','pitacco_private.marketplace_99food_prepare_held_v2(uuid,uuid,text,text,text,text)','EXECUTE');
 ASSERT (SELECT count(*)=3 FROM pg_constraint WHERE conname='multilojas_stage2_hold' AND convalidated);
END $fixture$;
SET CONSTRAINTS ALL IMMEDIATE;
SELECT 'THREE_HELD_ENROLLMENTS_OK' AS result;
