-- Read-only Control Center projection from the actual production configuration.
-- No generic release, enrollment, order or runtime gate is changed.
BEGIN;
CREATE OR REPLACE FUNCTION public.pitacco_owner_99food_production_status()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $$
DECLARE legacy_enabled integer; scoped_enabled integer; eligible_stores integer; latest timestamptz;
BEGIN
 IF auth.uid() IS NULL OR NOT coalesce((public.pitacco_control_access()->>'owner')::boolean,false) THEN
  RAISE EXCEPTION 'Sem permissão' USING ERRCODE='42501';
 END IF;
 SELECT count(*)::integer INTO legacy_enabled FROM pitacco_private.food99_production_pilot p WHERE p.enabled;
 SELECT max(a.created_at) INTO latest FROM pitacco_private.food99_production_admissions a
 JOIN pitacco_private.food99_production_pilot p ON p.store_id=a.store_id WHERE p.enabled;
 SELECT count(*)::integer INTO scoped_enabled
 FROM pitacco_private.marketplace_connections_v2 c
 JOIN pitacco_private.marketplace_99food_scope_v2 s ON s.connection_id=c.id AND s.store_id=c.store_id
 JOIN pitacco_private.marketplace_99food_runtime_v2 r ON r.connection_id=c.id
 JOIN pitacco_private.marketplace_99food_verified_activation_v2 v ON v.connection_id=c.id AND v.store_id=c.store_id
 WHERE c.provider='99food' AND c.environment='production' AND c.state='authorized'
 AND s.enabled AND r.admission_enabled AND r.native_enabled AND r.operational_admission_enabled;
 SELECT count(*)::integer INTO eligible_stores FROM pitacco_private.marketplace_intake_rollout_v2 WHERE provider='99food';
 RETURN jsonb_build_object('legacy_enabled',legacy_enabled,'scoped_enabled',scoped_enabled,
 'eligible_stores',eligible_stores,'last_legacy_admission',latest);
END $$;
REVOKE ALL ON FUNCTION public.pitacco_owner_99food_production_status() FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.pitacco_owner_99food_production_status() TO authenticated;
NOTIFY pgrst,'reload schema';
COMMIT;
