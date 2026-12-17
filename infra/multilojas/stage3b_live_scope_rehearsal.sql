-- #409 Stage 3B scope reconciliation: CLONE ONLY, never execute in production.
-- Derived from operator-exported production definitions 16 Dec 2026.
-- Only identity/gate selection changes; existing processing bodies preserved.
-- This is partial: admission, payment, native completion, own PIN/external
-- completion, host routing, and iFood still require reconciliation.
-- Execute with psql -X -1 -v ON_ERROR_STOP=1 in disposable isolated clone.
DO $hold$
BEGIN
 IF current_setting('pitacco.multilojas_rehearsal',true) IS DISTINCT FROM 'isolated'
 THEN RAISE EXCEPTION 'REHEARSAL_ONLY'; END IF;
 IF (SELECT count(*) FROM pg_constraint WHERE conname='multilojas_stage2_hold' AND convalidated
 AND conrelid IN ('pitacco_private.marketplace_intake_rollout_v2'::regclass,
 'pitacco_private.marketplace_99food_scope_v2'::regclass,'pitacco_private.marketplace_99food_runtime_v2'::regclass))<>3
 OR EXISTS(SELECT 1 FROM pitacco_private.marketplace_connections_v2)
 OR EXISTS(SELECT 1 FROM pitacco_private.marketplace_intake_rollout_v2)
 THEN RAISE EXCEPTION 'EMPTY_STAGE3A_CLONE_REQUIRED'; END IF;
END $hold$;

CREATE FUNCTION pitacco_private.marketplace_99food_shared_action_gate_v2(p_order uuid)
RETURNS TABLE(cutover_at timestamptz,print_enabled boolean,delivery_enabled boolean)
LANGUAGE sql STABLE SECURITY INVOKER SET search_path='' AS $gate$
 SELECT p.cutover_at,p.print_enabled,p.delivery_enabled
 FROM public.orders o JOIN pitacco_private.food99_production_pilot p
 ON p.store_id=o.store_id AND p.enabled AND p.actions_enabled
 WHERE o.id=p_order AND NOT (o.receipt?'marketplace_connection_id' or exists(select 1 from pitacco_private.marketplace_order_identity_v2 ml_x where ml_x.order_id=o.id))
 UNION ALL
 SELECT g.cutover_at,g.print_enabled,g.delivery_enabled
 FROM public.orders o CROSS JOIN LATERAL pitacco_private.marketplace_99food_action_gate_v2(o.id) g
 WHERE o.id=p_order AND (o.receipt?'marketplace_connection_id' or exists(select 1 from pitacco_private.marketplace_order_identity_v2 ml_x where ml_x.order_id=o.id));
$gate$;
REVOKE ALL ON FUNCTION pitacco_private.marketplace_99food_shared_action_gate_v2(uuid) FROM public,anon,authenticated,service_role;

CREATE TEMP TABLE ml3b_patches(signature text,expected_md5 text,step integer,before_text text,after_text text) ON COMMIT DROP;
INSERT INTO ml3b_patches VALUES
($mltext$pitacco_private.food99_production_auto_policy(uuid)$mltext$,$mltext$175ec5c5f599988a87f3bab83d73c8d3$mltext$,1,$mltext$and exists(select 1 from pitacco_private.food99_production_pilot p where p.store_id=p_store and p.enabled and p.actions_enabled)$mltext$,$mltext$and (exists(select 1 from pitacco_private.food99_production_pilot p where p.store_id=p_store and p.enabled and p.actions_enabled)
 or exists(select 1 from pitacco_private.marketplace_connections_v2 c
 join pitacco_private.marketplace_99food_runtime_v2 rt on rt.connection_id=c.id
 where c.store_id=p_store and rt.actions_enabled and pitacco_private.marketplace_99food_admission_ready_v2(c.id,c.store_id)))$mltext$),
($mltext$pitacco_private.food99_production_enqueue(uuid,uuid,text,integer,text)$mltext$,$mltext$edf629a96f4db259cf9d3c902dd47f5f$mltext$,1,$mltext$if not found or o.store_id is distinct from '8732707e-e0e4-47af-b930-3e7d2d9042b9'::uuid$mltext$,$mltext$if not found or (not (o.receipt?'marketplace_connection_id' or exists(select 1 from pitacco_private.marketplace_order_identity_v2 ml_x where ml_x.order_id=o.id)) and o.store_id is distinct from '8732707e-e0e4-47af-b930-3e7d2d9042b9'::uuid)$mltext$),
($mltext$pitacco_private.food99_production_enqueue(uuid,uuid,text,integer,text)$mltext$,$mltext$edf629a96f4db259cf9d3c902dd47f5f$mltext$,2,$mltext$select 1 from pitacco_private.food99_production_pilot p
 where p.store_id=o.store_id and p.enabled and p.actions_enabled and o.created_at>=p.cutover_at$mltext$,$mltext$select 1 from pitacco_private.marketplace_99food_shared_action_gate_v2(o.id) p where o.created_at>=p.cutover_at$mltext$),
($mltext$pitacco_private.food99_production_reserve(uuid)$mltext$,$mltext$0904a5f8b9ee1319154a1ce845bd479b$mltext$,1,$mltext$select 1 from pitacco_private.food99_production_pilot p where p.store_id=q.store_id and p.enabled and p.actions_enabled and o.created_at>=p.cutover_at$mltext$,$mltext$select 1 from pitacco_private.marketplace_99food_shared_action_gate_v2(o.id) p where o.created_at>=p.cutover_at$mltext$),
($mltext$pitacco_private.food99_production_can_send(uuid,boolean)$mltext$,$mltext$7542370fb68a08ada2ea7224b12cf4ce$mltext$,1,$mltext$join pitacco_private.food99_production_pilot p on p.store_id=o.store_id and p.enabled and p.actions_enabled$mltext$,$mltext$cross join lateral pitacco_private.marketplace_99food_shared_action_gate_v2(o.id) p$mltext$),
($mltext$pitacco_private.food99_production_action_effects()$mltext$,$mltext$22a3f7afcc9976b2e36befc78e30d0aa$mltext$,1,$mltext$g pitacco_private.food99_production_pilot%rowtype;$mltext$,$mltext$g record;$mltext$),
($mltext$pitacco_private.food99_production_action_effects()$mltext$,$mltext$22a3f7afcc9976b2e36befc78e30d0aa$mltext$,2,$mltext$select * into g from pitacco_private.food99_production_pilot
 where store_id=new.store_id and enabled and actions_enabled;$mltext$,$mltext$select gate.* into g from pitacco_private.marketplace_99food_shared_action_gate_v2(new.order_id) gate
 where exists(select 1 from public.orders ml_o where ml_o.id=new.order_id and ml_o.store_id=new.store_id);$mltext$),
($mltext$pitacco_private.food99_prod_guard_assignment(uuid,uuid,uuid,uuid,double precision,double precision,timestamp with time zone)$mltext$,$mltext$b427315b80ae076cf7718add7ac3c894$mltext$,1,$mltext$join pitacco_private.food99_production_pilot p on p.store_id=o.store_id and p.enabled and p.actions_enabled and p.delivery_enabled$mltext$,$mltext$join lateral pitacco_private.marketplace_99food_shared_action_gate_v2(o.id) p on p.delivery_enabled$mltext$),
($mltext$pitacco_private.food99_prod_guard_assignment(uuid,uuid,uuid,uuid,double precision,double precision,timestamp with time zone)$mltext$,$mltext$b427315b80ae076cf7718add7ac3c894$mltext$,2,$mltext$o.receipt->>'provider_app_id'='5764607618813790295'
 and o.receipt->>'provider_shop_id'='5764608224175853542'
 and o.receipt->>'provider_app_shop_id'=o.store_id::text$mltext$,$mltext$(case when (o.receipt?'marketplace_connection_id' or exists(select 1 from pitacco_private.marketplace_order_identity_v2 ml_x where ml_x.order_id=o.id)) then pitacco_private.marketplace_99food_persisted_scope_v2(o.id,o.store_id)
 else (o.receipt->>'provider_app_id'='5764607618813790295'
 and o.receipt->>'provider_shop_id'='5764608224175853542'
 and o.receipt->>'provider_app_shop_id'=o.store_id::text) end)$mltext$),
($mltext$pitacco_private.food99_prod_ready_departed(uuid,uuid)$mltext$,$mltext$befb2fb44e11dcffd1f7bdd25db8d23c$mltext$,1,$mltext$where d.id=p_delivery and d.store_id='8732707e-e0e4-47af-b930-3e7d2d9042b9'::uuid$mltext$,$mltext$where d.id=p_delivery and ((o.receipt?'marketplace_connection_id' or exists(select 1 from pitacco_private.marketplace_order_identity_v2 ml_x where ml_x.order_id=o.id)) or d.store_id='8732707e-e0e4-47af-b930-3e7d2d9042b9'::uuid)$mltext$),
($mltext$pitacco_private.food99_prod_ready_departed(uuid,uuid)$mltext$,$mltext$befb2fb44e11dcffd1f7bdd25db8d23c$mltext$,2,$mltext$o.receipt->>'provider_app_id'='5764607618813790295'
 and o.receipt->>'provider_shop_id'='5764608224175853542'
 and o.receipt->>'provider_app_shop_id'=o.store_id::text$mltext$,$mltext$(case when (o.receipt?'marketplace_connection_id' or exists(select 1 from pitacco_private.marketplace_order_identity_v2 ml_x where ml_x.order_id=o.id)) then pitacco_private.marketplace_99food_persisted_scope_v2(o.id,o.store_id)
 else (o.receipt->>'provider_app_id'='5764607618813790295'
 and o.receipt->>'provider_shop_id'='5764608224175853542'
 and o.receipt->>'provider_app_shop_id'=o.store_id::text) end)$mltext$),
($mltext$pitacco_private.food99_production_enqueue_auto()$mltext$,$mltext$573da3f5e0414043a60684e7e0b78fab$mltext$,1,$mltext$where p.store_id=s and p.source='99food' and p.status='pending'$mltext$,$mltext$where p.store_id=s and p.source='99food' and p.status='pending'
 and not (p.receipt?'marketplace_connection_id' or exists(select 1 from pitacco_private.marketplace_order_identity_v2 ml_x where ml_x.order_id=p.id))$mltext$);

CREATE TEMP TABLE ml3b_originals ON COMMIT DROP AS
SELECT DISTINCT p.oid,pg_get_functiondef(p.oid) AS definition,p.proowner,p.proacl
FROM pg_proc p JOIN pg_temp.ml3b_patches r ON p.oid=to_regprocedure(r.signature);
DO $reconcile$
DECLARE target record; piece record; old_body text; next_body text; observed text; ident oid;
BEGIN
 FOR target IN SELECT DISTINCT signature,expected_md5 FROM pg_temp.ml3b_patches ORDER BY signature LOOP
  ident:=to_regprocedure(target.signature);
  SELECT definition INTO STRICT old_body FROM pg_temp.ml3b_originals WHERE oid=ident;
  IF md5(old_body)<>target.expected_md5 THEN
   RAISE EXCEPTION 'LIVE_DEFINITION_CHANGED: % expected % got %',target.signature,target.expected_md5,md5(old_body);
  END IF;
  next_body:=old_body;
  FOR piece IN SELECT * FROM pg_temp.ml3b_patches WHERE signature=target.signature ORDER BY step LOOP
   IF length(next_body)-length(replace(next_body,piece.before_text,''))<>length(piece.before_text)
   THEN RAISE EXCEPTION 'EXACT_SCOPE_ANCHOR_NOT_UNIQUE: % step %',target.signature,piece.step; END IF;
   next_body:=replace(next_body,piece.before_text,piece.after_text);
  END LOOP;
  EXECUTE next_body;
  observed:=pg_get_functiondef(ident);
  FOR piece IN SELECT * FROM pg_temp.ml3b_patches WHERE signature=target.signature ORDER BY step DESC LOOP
   IF length(observed)-length(replace(observed,piece.after_text,''))<>length(piece.after_text)
   THEN RAISE EXCEPTION 'PATCH_REVERSAL_NOT_UNIQUE: %',target.signature; END IF;
   observed:=replace(observed,piece.after_text,piece.before_text);
  END LOOP;
  IF observed IS DISTINCT FROM old_body THEN RAISE EXCEPTION 'ORIGINAL_BODY_NOT_PRESERVED: %',target.signature; END IF;
  RAISE NOTICE 'SCOPE_ONLY_PATCH_OK: %',target.signature;
 END LOOP;
 IF EXISTS(SELECT 1 FROM pg_temp.ml3b_originals b JOIN pg_proc p ON p.oid=b.oid
 WHERE p.proowner IS DISTINCT FROM b.proowner OR p.proacl IS DISTINCT FROM b.proacl)
 THEN RAISE EXCEPTION 'ACL_OR_OWNER_CHANGED'; END IF;
END $reconcile$;
DO $negative$
BEGIN
 IF EXISTS(SELECT 1 FROM pitacco_private.marketplace_99food_shared_action_gate_v2(gen_random_uuid()))
 OR pitacco_private.food99_production_reserve(gen_random_uuid()) IS DISTINCT FROM false
 OR pitacco_private.food99_production_can_send(gen_random_uuid(),false) IS DISTINCT FROM false
 OR pitacco_private.food99_prod_ready_departed(gen_random_uuid(),gen_random_uuid()) IS DISTINCT FROM false
 OR pitacco_private.marketplace_99food_runtime_registry_v2() IS DISTINCT FROM '[]'::jsonb
 THEN RAISE EXCEPTION 'NEGATIVE_SCOPE_TEST_FAILED'; END IF;
END $negative$;
SELECT 'MULTILOJAS_3B_SCOPE_REHEARSAL_OK_PARTIAL' AS result;
