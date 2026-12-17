-- CLONE ONLY; synthetic provider evidence and real SQL functions.
DO $pre$
BEGIN
 IF current_setting('pitacco.multilojas_rehearsal',true) IS DISTINCT FROM 'isolated'
 OR EXISTS(SELECT 1 FROM public.orders) OR EXISTS(SELECT 1 FROM pitacco_private.marketplace_connections_v2)
 THEN RAISE EXCEPTION 'EMPTY_ISOLATED_CLONE_REQUIRED'; END IF;
END $pre$;
SET LOCAL plpgsql.check_asserts=on;
ALTER TABLE pitacco_private.marketplace_intake_rollout_v2 DROP CONSTRAINT multilojas_stage2_hold;
ALTER TABLE pitacco_private.marketplace_99food_scope_v2 DROP CONSTRAINT multilojas_stage2_hold;
ALTER TABLE pitacco_private.marketplace_99food_runtime_v2 DROP CONSTRAINT multilojas_stage2_hold;
DO $test$
DECLARE a uuid:=gen_random_uuid(); manager uuid:=gen_random_uuid(); owner_id uuid:=gen_random_uuid();
 merchants uuid[]:=ARRAY[gen_random_uuid(),gen_random_uuid(),gen_random_uuid()];
 connections uuid[]; m uuid; c uuid; req uuid; e uuid; ev uuid; l uuid; o uuid; rev uuid;
 r jsonb; j jsonb; i integer; old_count bigint;
 cutoff timestamptz; created timestamptz; event_done boolean; event_lease uuid; suppressed boolean;
BEGIN
 INSERT INTO auth.users(id,email) VALUES(manager,manager::text||'@example.invalid'),(owner_id,owner_id::text||'@example.invalid');
 INSERT INTO public.stores(id,name,delivery_mode,dispatch_mode,latitude,longitude)
 VALUES(a,'Synthetic iFood scope','propria','manual',-22.75,-43.43);
 INSERT INTO public.store_members(store_id,user_id,role) VALUES(a,manager,'gestor');
 INSERT INTO pitacco_private.platform_owner(user_id) VALUES(owner_id);
 INSERT INTO pitacco_private.commercial_contracts(store_id,revision,plan_code,effective_from,terms,assigned_by)
 SELECT a,v.revision,'free',(now() at time zone 'America/Sao_Paulo')::date-7,x,manager
 FROM pitacco_private.plan_catalog_versions v CROSS JOIN LATERAL jsonb_array_elements(v.plans) x
 WHERE v.revision=(SELECT revision FROM public.pitacco_plan_catalog_signal WHERE singleton) AND x->>'code'='free';
 -- A schema-only restore has no singleton seed row. Recreate it only
 -- inside this rollback fixture, and prove the existing release guard
 -- rejects a real request before enabling the synthetic integration.
 INSERT INTO pitacco_private.ifood_control(singleton,merchant_linking)
 VALUES(true,false) ON CONFLICT(singleton) DO UPDATE SET merchant_linking=false;
 PERFORM set_config('request.jwt.claim.sub',manager::text,true);
 BEGIN
  PERFORM public.pitacco_ifood_central_request(a,merchants[2]);
  RAISE EXCEPTION 'Disabled integration accepted a request';
 EXCEPTION WHEN raise_exception THEN
  IF SQLERRM<>'Integração ainda não liberada' THEN RAISE; END IF;
 END;
 ASSERT public.pitacco_ifood_linking_status() IS FALSE;
 UPDATE pitacco_private.ifood_control SET merchant_linking=true WHERE singleton;
 ASSERT public.pitacco_ifood_linking_status() IS TRUE;
 ASSERT (SELECT count(*)=1 FROM pitacco_private.ifood_control WHERE singleton AND merchant_linking);
 PERFORM set_config('request.jwt.claim.sub','',true);
 RAISE NOTICE 'IFOOD_CONTROLE_LIBERACAO_CLONE_OK';
 INSERT INTO pitacco_private.ifood_merchants(merchant_id,store_id,test_only,enabled,credential)
 VALUES(merchants[1],a,false,true,NULL);
 connections:=pitacco_private.marketplace_import_ifood_v2(a);
 ASSERT cardinality(connections)=1;
 INSERT INTO pitacco_private.marketplace_intake_rollout_v2(store_id,provider) VALUES(a,'ifood');
 FOR i IN 2..3 LOOP
  PERFORM set_config('request.jwt.claim.sub',manager::text,true);
  req:=public.pitacco_ifood_central_request(a,merchants[i]);
  ASSERT public.pitacco_ifood_central_request(a,merchants[i])=req;
  PERFORM set_config('request.jwt.claim.sub',owner_id::text,true);
  PERFORM public.pitacco_owner_ifood_central_review(req,'awaiting');
  ASSERT public.pitacco_ifood_central_approve(req,owner_id,merchants[i],'Marca iFood '||i);
  ASSERT EXISTS(SELECT 1 FROM pitacco_private.marketplace_connections_v2 WHERE store_id=a AND provider='ifood' AND slot=i AND external_shop_id=merchants[i]::text AND state='authorized');
 END LOOP;
 PERFORM set_config('request.jwt.claim.sub',manager::text,true);
 BEGIN
  PERFORM public.pitacco_ifood_central_request(a,gen_random_uuid());
  RAISE EXCEPTION 'Fourth iFood account accepted';
 EXCEPTION WHEN raise_exception THEN
  IF sqlerrm<>'Limite de contas iFood atingido' THEN RAISE; END IF;
 END;
 PERFORM set_config('request.jwt.claim.sub','',true);
 UPDATE pitacco_private.marketplace_intake_rollout_v2 SET enabled=true WHERE store_id=a AND provider='ifood';
 RAISE NOTICE 'IFOOD_TRES_CONTAS_AUTORIZADAS_LIMITE_OK';
 -- now() is fixed at transaction start. A store created or enabled in
 -- this same transaction may have an admission cutoff at or after now().
 -- Use actual later creation time, never change or bypass that cutoff.
 SELECT max(cutoff_at) INTO cutoff FROM pitacco_private.marketplace_admission_cutoffs WHERE store_id=a;
 RAISE NOTICE 'IFOOD_CUTOFF_PRESENTE=% TEMPO_TRANSACAO=% CUTOFF=%',cutoff IS NOT NULL,now(),cutoff;

 INSERT INTO public.print_sectors(store_id,sector,printer,width,copies,enabled,sources)
 VALUES(a,'fixture-ifood','CI',80,1,true,ARRAY['ifood']::text[]);
 FOR i IN 1..3 LOOP
  m:=merchants[i]; e:=gen_random_uuid(); ev:=gen_random_uuid();
  SELECT id INTO STRICT c FROM pitacco_private.marketplace_connections_v2 WHERE store_id=a AND provider='ifood' AND slot=i;
  SELECT revision INTO STRICT rev FROM pitacco_private.marketplace_brand_current_v2 WHERE connection_id=c;
  PERFORM pitacco_private.marketplace_brand_save_v2(a,c,rev,'Marca iFood '||i,'keep',NULL);
  created:=clock_timestamp();
  IF cutoff IS NOT NULL AND created<=cutoff THEN
   RAISE EXCEPTION 'IFOOD_FIXTURE_CUTOFF_NOT_REACHED: created=% cutoff=%',created,cutoff;
  END IF;
  IF pitacco_private.ifood_suppress_new_order(m,e) THEN
   RAISE EXCEPTION 'IFOOD_FIXTURE_SUPPRESSED_BEFORE_ENQUEUE: conta=% gate=%',i,pitacco_private.control_store_order_gate(a)->>'plan_access';
  END IF;
  ASSERT public.pitacco_ifood_central_enqueue(ev,m,e,'PLACED',now(),true);
  RAISE NOTICE 'IFOOD_CONTA_%_EVENTO_ENFILEIRADO',i;
  SELECT lease INTO l FROM public.pitacco_ifood_claim(ev);
  ASSERT l IS NOT NULL;
  ASSERT EXISTS(SELECT 1 FROM pitacco_private.ifood_events WHERE id=ev AND lease=l AND done_at IS NULL);
  IF pitacco_private.ifood_suppress_new_order(m,e) THEN
   RAISE EXCEPTION 'IFOOD_FIXTURE_SUPPRESSED_AFTER_CLAIM: conta=% gate=%',i,pitacco_private.control_store_order_gate(a)->>'plan_access';
  END IF;
  r:=jsonb_build_object('external_order_id',e,'merchant_id',m,'total',20,'created_at',created,'display_number','1234',
   'items','[{"name":"Fixture","quantity":1,"unit_price":20,"total":20,"modifiers":[]}]'::jsonb,'logistics','loja','address','Fixture');
  PERFORM public.pitacco_ifood_complete(ev,l,r,false);
  SELECT order_id INTO o FROM pitacco_private.ifood_order_links WHERE external_id=e AND merchant_id=m;
  IF o IS NULL THEN
   SELECT done_at IS NOT NULL,lease INTO event_done,event_lease FROM pitacco_private.ifood_events WHERE id=ev;
   SELECT EXISTS(SELECT 1 FROM pitacco_private.ifood_suppressed_orders WHERE merchant_id=m AND external_order_id=e) INTO suppressed;
   RAISE EXCEPTION 'IFOOD_FIXTURE_NO_LINK: conta=% done=% lease_present=% suppressed=% cutoff=% created=% gate=%',
    i,event_done,event_lease IS NOT NULL,suppressed,cutoff,created,pitacco_private.control_store_order_gate(a)->>'plan_access';
  END IF;
  ASSERT EXISTS(SELECT 1 FROM public.orders WHERE id=o AND store_id=a AND gross=20 AND receipt->>'marketplace_connection_id'=c::text AND receipt->'marketplace_identity'->>'name'='Marca iFood '||i);
  ASSERT pitacco_private.marketplace_ifood_project_new_order_v2(ev,o,a,m,e);
  ASSERT (SELECT count(*)=1 FROM pitacco_private.marketplace_order_identity_v2 WHERE order_id=o);
  SELECT receipt->'marketplace_identity' INTO j FROM public.orders WHERE id=o;
  SELECT revision INTO STRICT rev FROM pitacco_private.marketplace_brand_current_v2 WHERE connection_id=c;
  PERFORM pitacco_private.marketplace_brand_save_v2(a,c,rev,'Marca alterada '||i,'keep',NULL);
  ASSERT (SELECT receipt->'marketplace_identity'=j FROM public.orders WHERE id=o);
  -- If the native event produced jobs, they must already have the brand.
  ASSERT NOT EXISTS(SELECT 1 FROM public.print_jobs WHERE order_id=o AND receipt->'marketplace_identity' IS DISTINCT FROM j);
  RAISE NOTICE 'IFOOD_CONTA_%_AUTORIZACAO_RECEBIMENTO_MARCA_OK',i;
 END LOOP;
 ASSERT (SELECT count(*)=3 FROM public.orders WHERE store_id=a);
 ASSERT (SELECT count(*)=3 FROM pitacco_private.marketplace_order_identity_v2 WHERE store_id=a);
END $test$;
SET CONSTRAINTS ALL IMMEDIATE;
SELECT 'THREE_IFOOD_AUTH_INTAKE_BRAND_SCENARIOS_OK' AS result;
