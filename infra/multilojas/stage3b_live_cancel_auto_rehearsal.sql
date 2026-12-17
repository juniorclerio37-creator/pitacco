-- Clone-only reconciliation of the production cancellation body and automatic queue policy.
SET LOCAL plpgsql.check_asserts=on;
DO $pre$
BEGIN
 IF current_setting('pitacco.multilojas_rehearsal',true) IS DISTINCT FROM 'isolated'
 OR to_regprocedure('pitacco_private.food99_finalize_finance_common_v2(uuid,uuid,jsonb)') IS NULL
 OR EXISTS(SELECT 1 FROM public.orders)
 OR EXISTS(SELECT 1 FROM pitacco_private.marketplace_connections_v2)
 OR (SELECT count(*) FROM pg_constraint WHERE conname='multilojas_stage2_hold' AND convalidated)<>3
 THEN RAISE EXCEPTION 'EMPTY_ISOLATED_CLONE_REQUIRED'; END IF;
 IF md5(pg_get_functiondef('pitacco_private.food99_production_reconcile_cancel(text,uuid,integer,bigint)'::regprocedure)) IS DISTINCT FROM '70560b2b09ca16d8aa127f42973732be'
 THEN RAISE EXCEPTION 'LIVE_CANCEL_DEFINITION_CHANGED'; END IF;
END $pre$;
CREATE TEMP TABLE ml3bc_before ON COMMIT DROP AS
SELECT p.oid,pg_get_functiondef(p.oid) AS definition,p.proowner,p.proacl FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
WHERE n.nspname IN ('public','pitacco_private') AND p.prokind IN ('f','p');
CREATE FUNCTION pitacco_private.food99_cancel_common_v2(p_connection uuid,p_store uuid,p_external text, p_request uuid, p_status integer, p_observed bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare o public.orders%rowtype; s constant uuid:=coalesce(p_store,'8732707e-e0e4-47af-b930-3e7d2d9042b9'::uuid); collected_ids uuid[];
begin
 if p_external is null or p_external!~'^[1-9][0-9]{0,18}$'
 or p_request is null or p_status is null or p_status not in (901,902,903,921,922,923,941,942,943,944,945,946,961,971,981)
 or p_observed is null or p_observed not between extract(epoch from clock_timestamp())-30 and extract(epoch from clock_timestamp())+5
 or (case when p_connection is null then not exists(select 1 from pitacco_private.food99_production_pilot where store_id=s and enabled)
 else not pitacco_private.marketplace_99food_admission_ready_v2(p_connection,s) end)
 then return jsonb_build_object('status','review');end if;
 select p.* into o from public.orders p join pitacco_private.food99_production_admissions a
 on a.order_id=p.id and a.store_id=p.store_id and a.request_id=p.request_id
 where a.store_id=s and a.provider_order_id=p_external and a.request_id=p_request
 and p.source='99food' and p.receipt->>'external_order_id'=p_external
 and p.receipt->>'environment'='production' and p.receipt->'provider_sandbox'='false'::jsonb
 and p.receipt->'is_test'='false'::jsonb and p.receipt->'test'='false'::jsonb
 and (case when p_connection is null then
 (not (p.receipt?'marketplace_connection_id') and not exists(select 1 from pitacco_private.marketplace_order_identity_v2 x where x.order_id=p.id)
 and p.receipt->>'provider_app_id'='5764607618813790295'
 and p.receipt->>'provider_shop_id'='5764608224175853542'
 and p.receipt->>'provider_app_shop_id'=s::text)
 else pitacco_private.marketplace_99food_resolve_order_v2(p.id,s)->>'connection_id'=p_connection::text end) for update of p;
 if not found then return jsonb_build_object('status','not_admitted');end if;
 if o.status='cancelled' and o.receipt->'provider_status'=to_jsonb(p_status)
 and o.receipt ? 'provider_cancel_confirmed_at' then return jsonb_build_object('status','duplicate');end if;
 if o.status not in ('pending','accepted') or o.preparation_status='completed'
 or o.receipt->'provider_status' not in ('100'::jsonb,'200'::jsonb,'400'::jsonb,'500'::jsonb)
 or not (o.receipt->>'logistics'='loja' or (o.receipt->>'logistics'='marketplace' and pitacco_private.food99_native_completion_eligible(o.id,o.store_id,o.request_id,o.receipt)))
 or exists(select 1 from pitacco_private.food99_production_actions j where j.order_id=o.id
 and j.state in ('reserved','acknowledged') and j.action<>'cancel'
 and greatest(j.created_at,coalesce(j.acknowledged_at,j.created_at))>clock_timestamp()-interval '2 minutes')
 then return jsonb_build_object('status','review');end if;
 perform 1 from public.deliveries d where d.order_id=o.id order by d.id for update;
 -- Native marketplace cancellation never changes a Pitacco courier's custody.
 if o.receipt->>'logistics'='marketplace' and exists(select 1 from public.deliveries d where d.order_id=o.id) then
  return jsonb_build_object('status','review');end if;
 if exists(select 1 from public.deliveries d where d.order_id=o.id and
 (d.store_id is distinct from o.store_id or d.source is distinct from '99food' or d.logistics_provider is distinct from 'loja'
 or d.status='entregue' or d.delivery_code_verified_at is not null
 or (d.collected_at is not null and not exists(select 1 from public.couriers c where c.id=d.courier_id and c.store_id=d.store_id and c.fleet_type='propria'))))
 then return jsonb_build_object('status','review');end if;
 select coalesce(array_agg(d.id),'{}'::uuid[]) into collected_ids from public.deliveries d
 where d.order_id=o.id and d.collected_at is not null;
 update public.orders set status='cancelled',
 receipt=receipt||jsonb_build_object('provider_status',p_status,'provider_cancel_confirmed_at',clock_timestamp(),'provider_refund_review_required',true)
 where id=o.id;
 update public.deliveries set status='cancelada',updated_at=clock_timestamp()
 where order_id=o.id and store_id=s and status not in ('entregue','cancelada');
 -- Only collected deliveries depend on the separately installed return workflow.
 if cardinality(collected_ids)>0 then
  if to_regclass('pitacco_private.own_delivery_returns') is null then
   raise exception '99FOOD_PRODUCTION_RETURN_WORKFLOW_MISSING';end if;
  if exists(select 1 from unnest(collected_ids) x(id) where not exists(
   select 1 from pitacco_private.own_delivery_returns q where q.delivery_id=x.id and q.order_id=o.id
   and q.store_id=s and q.reason='customer_cancelled' and q.state in ('returning','at_store','received')))
  then raise exception '99FOOD_PRODUCTION_RETURN_NOT_PRESERVED';end if;
 end if;
 update pitacco_private.food99_production_actions set state='review',provider_status=p_status
 where order_id=o.id and store_id=s and state<>'committed' and action<>'cancel';
 update pitacco_private.food99_production_actions set state='committed',provider_status=p_status,committed_at=clock_timestamp()
 where order_id=o.id and store_id=s and action='cancel' and state='acknowledged' and provider_errno=0;
 insert into public.operation_audit(store_id,order_id,action,details)
 values(s,o.id,'99food_production_cancel_confirmed',jsonb_build_object('provider_status',p_status,'official_observed_epoch',p_observed,'refund_review_required',true));
 return jsonb_build_object('status','cancelled');
end $function$
;
REVOKE ALL ON FUNCTION pitacco_private.food99_cancel_common_v2(uuid,uuid,text,uuid,integer,bigint) FROM public,anon,authenticated,service_role;
CREATE OR REPLACE FUNCTION pitacco_private.food99_production_reconcile_cancel(p_external text,p_request uuid,p_status integer,p_observed bigint)
 RETURNS jsonb LANGUAGE plpgsql SET search_path='' AS $common$
 BEGIN RETURN pitacco_private.food99_cancel_common_v2(NULL,NULL,p_external,p_request,p_status,p_observed); END $common$;
CREATE OR REPLACE FUNCTION pitacco_private.marketplace_99food_reconcile_cancel_v2(p_connection uuid,p_store uuid,p_external text,p_request uuid,p_status integer,p_observed bigint)
 RETURNS jsonb LANGUAGE plpgsql SET search_path='' AS $common$
 BEGIN
 IF p_connection IS NULL OR p_store IS NULL THEN RETURN jsonb_build_object('status','review'); END IF;
 RETURN pitacco_private.food99_cancel_common_v2(p_connection,p_store,p_external,p_request,p_status,p_observed);
 END $common$;
create or replace function pitacco_private.marketplace_99food_enqueue_auto_v2(p_connection uuid,p_store uuid)
returns jsonb language plpgsql security invoker set search_path='' as $scoped_auto$
declare o uuid;
begin
 if not pitacco_private.food99_production_auto_policy(p_store)
 or not pitacco_private.marketplace_99food_admission_ready_v2(p_connection,p_store)
 or pitacco_private.control_store_order_gate(p_store)->>'orders_blocked' is distinct from 'false'
 or pitacco_private.control_store_order_gate(p_store)->>'plan_access' is distinct from 'ready' then return null;end if;
 select p.id into o from public.orders p
 join pitacco_private.marketplace_order_identity_v2 x on x.order_id=p.id and x.store_id=p.store_id
 join pitacco_private.food99_production_admissions a on a.order_id=p.id and a.store_id=p.store_id and a.request_id=p.request_id
 cross join lateral pitacco_private.marketplace_99food_action_gate_v2(p.id) g
 where p.store_id=p_store and x.connection_id=p_connection and p.source='99food' and p.status='pending'
 and p.preparation_status='preparing' and p.receipt->'provider_status'='100'::jsonb
 and p.created_at>=g.cutover_at and p.scheduled_for is null
 and not exists(select 1 from pitacco_private.food99_production_actions q where q.order_id=p.id)
 order by p.created_at desc,p.id limit 1 for update of p skip locked;
 if not found then return null;end if;
 return pitacco_private.food99_production_enqueue(o,null,'confirm');
end $scoped_auto$;
DO $post$
BEGIN
 IF EXISTS(SELECT 1 FROM pg_temp.ml3bc_before b LEFT JOIN pg_proc p ON p.oid=b.oid
 WHERE p.oid IS NULL OR p.proowner IS DISTINCT FROM b.proowner OR p.proacl IS DISTINCT FROM b.proacl
 OR (p.oid NOT IN ('pitacco_private.food99_production_reconcile_cancel(text,uuid,integer,bigint)'::regprocedure,
 'pitacco_private.marketplace_99food_reconcile_cancel_v2(uuid,uuid,text,uuid,integer,bigint)'::regprocedure,
 'pitacco_private.marketplace_99food_enqueue_auto_v2(uuid,uuid)'::regprocedure)
 AND pg_get_functiondef(p.oid) IS DISTINCT FROM b.definition))
 THEN RAISE EXCEPTION 'UNEXPECTED_FUNCTION_CHANGE'; END IF;
 IF pitacco_private.marketplace_99food_enqueue_auto_v2(gen_random_uuid(),gen_random_uuid()) IS NOT NULL
 OR pitacco_private.marketplace_99food_reconcile_cancel_v2(NULL,NULL,'1',gen_random_uuid(),921,extract(epoch from now())::bigint)->>'status' IS DISTINCT FROM 'review'
 THEN RAISE EXCEPTION 'SCOPE_NEGATIVE_TEST_FAILED'; END IF;
END $post$;
SELECT 'MULTILOJAS_3B_CANCEL_AND_AUTO_REHEARSAL_OK' AS result;
