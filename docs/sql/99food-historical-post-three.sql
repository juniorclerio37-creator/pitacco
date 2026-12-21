-- One-session historical posting. All checks execute before COMMIT.
-- Never disable triggers; abort if the audited INSERT contract has changed.
CREATE OR REPLACE FUNCTION pg_temp.food99_post_history(p_batch jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY INVOKER SET search_path='' AS $post$
DECLARE
 s constant uuid:='8732707e-e0e4-47af-b930-3e7d2d9042b9';
 expected constant jsonb:='{"learn_verified_delivery_address":"019df4f0c92db0d77b2b14bef4a8ef47","mp_commercial_order_gate":"d8bfe4f70a479d84b53d73ef2e7b305f","pitacco_capture_payment_failure":"cc08e61f0ed97a62721cbafba4749954","pitacco_cash_change_at_checkout":"61a4d97bba701813d2bea4617a7904e1","pitacco_commercial_order_guard":"6bc634bb5b021c44c431e22edc793a3f","pitacco_enforce_subscription_before_new_order":"78a0fdc81294b0f80c084b82b7fe5407","pitacco_enqueue_merchant_push":"c0cabb91c806d68c0314758de8139e34","pitacco_ensure_fresh_ifood_print_jobs":"91d297b8d79b326989a247a26fdb414b","pitacco_fiado_after_order":"04ccc137294a4aad96704e66d1e03a4f","pitacco_fiado_before_order":"1c91e3c01265c3b0f3f9547ea72062ec","pitacco_guard_own_checkout_block":"079c991ab751fd65deb37b5c5b9275c2","pitacco_guard_polygon_delivery_insert":"83cc1a4a47b622a012b4c9a93164de39","pitacco_order_number_before_insert":"f95cc1cb64cf579effff37cb3f9bd20e","pitacco_orders_push_trigger":"e541ee1a7f0c3ed962d99edf89cefcb1","pitacco_snapshot_delivery_eta":"fae1fa1f08c340edd4fb6764dd35cfae","zz_fanout_device_print":"16d1048d2705df64c610c980822ded1e"}'::jsonb;
 actual jsonb; c jsonb; r jsonb; a jsonb; oid text; req uuid; digest text; ep bigint;
 j pitacco_private.food99_historical_recovery%rowtype;
 created_id uuid; saved public.orders%rowtype; base_cents bigint; gross_value numeric;
 total_base bigint:=0; inserted integer:=0; own_count integer:=0; platform_count integer:=0;
BEGIN
 IF session_user<>'postgres' OR current_user<>'postgres' THEN RAISE EXCEPTION 'HISTORY_HOST_ONLY'; END IF;
 IF jsonb_typeof(p_batch) IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'HISTORY_BATCH_INVALID'; END IF;
 IF jsonb_array_length(p_batch)<>3 THEN RAISE EXCEPTION 'HISTORY_EXPECTED_THREE'; END IF;
 LOCK TABLE public.orders IN ROW EXCLUSIVE MODE;
 SELECT coalesce(jsonb_object_agg(t.tgname,md5(pg_get_functiondef(p.oid))),'{}'::jsonb) INTO actual
 FROM pg_trigger t JOIN pg_proc p ON p.oid=t.tgfoid
 WHERE t.tgrelid='public.orders'::regclass AND NOT t.tgisinternal AND t.tgenabled<>'D' AND (t.tgtype & 4)<>0;
 IF actual IS DISTINCT FROM expected THEN RAISE EXCEPTION 'HISTORY_TRIGGER_CONTRACT_CHANGED'; END IF;
 FOR c IN SELECT value FROM jsonb_array_elements(p_batch) ORDER BY value->>'provider_order_id' LOOP
  oid:=c->>'provider_order_id'; req:=(c->>'request_id')::uuid; digest:=c->>'event_digest'; ep:=(c->>'created_epoch')::bigint; r:=c->'receipt';
  IF c->>'store_id' IS DISTINCT FROM s::text OR coalesce(oid,'')!~'^[1-9][0-9]{0,18}$'
   OR req IS NULL OR coalesce(digest,'')!~'^[a-f0-9]{64}$' OR ep IS NULL
   OR to_timestamp(ep)>clock_timestamp()-interval '10 minutes'
   OR c->>'status' IS DISTINCT FROM 'accepted' OR c->>'preparation_status' IS DISTINCT FROM 'completed'
   OR c->'database_write_allowed' IS DISTINCT FROM 'false'::jsonb
   OR c->'financial_posting_authorized' IS DISTINCT FROM 'false'::jsonb
  THEN RAISE EXCEPTION 'HISTORY_CANDIDATE_INVALID'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended('99food-production:'||s::text||':'||oid,0));
  SELECT * INTO j FROM pitacco_private.food99_historical_recovery WHERE store_id=s AND provider_order_id=oid FOR UPDATE;
  IF NOT FOUND OR j.state IS DISTINCT FROM 'captured' OR j.request_id IS DISTINCT FROM req
   OR j.event_digest IS DISTINCT FROM digest OR j.event_timestamp IS DISTINCT FROM ep
   OR j.evidence->'provider_status' IS DISTINCT FROM '600'::jsonb
   OR j.evidence->'historical_only' IS DISTINCT FROM 'true'::jsonb
  THEN RAISE EXCEPTION 'HISTORY_JOURNAL_CONFLICT'; END IF;
  IF EXISTS(SELECT 1 FROM pitacco_private.food99_production_admissions WHERE store_id=s AND (provider_order_id=oid OR request_id=req))
   OR EXISTS(SELECT 1 FROM public.orders WHERE store_id=s AND (request_id=req OR (source='99food' AND receipt->>'external_order_id'=oid)))
  THEN RAISE EXCEPTION 'HISTORY_ALREADY_ADMITTED'; END IF;
  a:=j.evidence#>'{original_finance_cents,amounts}';
  IF jsonb_typeof(r) IS DISTINCT FROM 'object'
   OR r->>'source' IS DISTINCT FROM '99food' OR r->>'environment' IS DISTINCT FROM 'production'
   OR r->>'provider_app_id' IS DISTINCT FROM '5764607618813790295'
   OR r->>'provider_shop_id' IS DISTINCT FROM '5764608224175853542'
   OR r->>'provider_app_shop_id' IS DISTINCT FROM s::text
   OR r->'is_test' IS DISTINCT FROM 'false'::jsonb OR r->'test' IS DISTINCT FROM 'false'::jsonb OR r->'provider_sandbox' IS DISTINCT FROM 'false'::jsonb
   OR r->>'external_order_id' IS DISTINCT FROM oid
   OR r->>'display_number' IS DISTINCT FROM j.evidence->>'display_number'
   OR r->>'external_order_number' IS DISTINCT FROM r->>'display_number'
   OR r->'provider_status' IS DISTINCT FROM '600'::jsonb
   OR r->'provider_historical_recovery' IS DISTINCT FROM 'true'::jsonb
   OR r->'provider_historical_event_epoch' IS DISTINCT FROM to_jsonb(ep)
   OR r->'provider_settlement_unverified' IS DISTINCT FROM 'true'::jsonb
   OR r->'provider_payment_review' IS DISTINCT FROM 'false'::jsonb
   OR r->>'payment_status' IS DISTINCT FROM 'paid' OR coalesce(r->>'payment','') NOT IN ('PIX','ONLINE')
   OR r->'payment_online' IS DISTINCT FROM 'true'::jsonb
   OR r->'payment_on_delivery' IS DISTINCT FROM 'false'::jsonb OR r->'collect_on_delivery' IS DISTINCT FROM 'false'::jsonb
   OR r->'amount_to_collect' IS DISTINCT FROM '0'::jsonb
   OR r ?| ARRAY['provider_dispatch','customer_phone','customer_virtual_phone','customer_locator','change_for']
   OR jsonb_typeof(r->'items') IS DISTINCT FROM 'array'
   OR j.evidence#>'{original_finance_cents,payment_method}' IS DISTINCT FROM '1'::jsonb
   OR j.evidence#>'{final_finance_cents,payment_method}' IS DISTINCT FROM '1'::jsonb
   OR a->'refund_price' IS DISTINCT FROM '0'::jsonb
   OR j.evidence#>'{final_finance_cents,amounts,refund_price}' IS DISTINCT FROM '0'::jsonb
   OR jsonb_typeof(r->'subtotal') IS DISTINCT FROM 'number'
   OR jsonb_typeof(r->'discount') IS DISTINCT FROM 'number'
   OR (r->>'subtotal')::numeric*100 IS DISTINCT FROM (a->>'order_price')::numeric
   OR (r->>'discount')::numeric*100 IS DISTINCT FROM (a->>'items_discount')::numeric
  THEN RAISE EXCEPTION 'HISTORY_RECEIPT_CONFLICT'; END IF;
  IF jsonb_array_length(r->'items')<1 THEN RAISE EXCEPTION 'HISTORY_ITEMS'; END IF;
  base_cents:=pitacco_private.commission_product_base_by_source('99food',r);
  IF base_cents IS NULL OR base_cents<=0 THEN RAISE EXCEPTION 'HISTORY_BASE_UNKNOWN'; END IF;
  IF r->>'logistics'='marketplace' AND j.evidence->>'mode'='platform' THEN
   IF pitacco_private.food99_native_financial_basis(r) IS DISTINCT FROM base_cents
    OR r->'provider_verified_platform' IS DISTINCT FROM 'true'::jsonb
    OR r->'provider_customer_total_unknown' IS DISTINCT FROM to_jsonb(r->>'provider_customer_total' IS NULL)
    OR r->'total' IS DISTINCT FROM r->'provider_customer_total'
    OR (r->>'total')::numeric*100 IS DISTINCT FROM (a->>'real_pay_price')::numeric
   THEN RAISE EXCEPTION 'HISTORY_NATIVE_FINANCIAL'; END IF;
   gross_value:=base_cents::numeric/100; platform_count:=platform_count+1;
  ELSIF r->>'logistics'='loja' AND j.evidence->>'mode'='own' THEN
   IF r->'provider_verified_own' IS DISTINCT FROM 'true'::jsonb
    OR r->'provider_paid_own_verified' IS DISTINCT FROM 'true'::jsonb
    OR jsonb_typeof(r->'total') IS DISTINCT FROM 'number'
    OR (r->>'total')::numeric*100 IS DISTINCT FROM (a->>'real_pay_price')::numeric
    OR base_cents IS DISTINCT FROM ((r->>'subtotal')::numeric*100-(r->>'discount')::numeric*100)::bigint
   THEN RAISE EXCEPTION 'HISTORY_OWN_FINANCIAL'; END IF;
   gross_value:=(r->>'total')::numeric; own_count:=own_count+1;
  ELSE RAISE EXCEPTION 'HISTORY_MODE'; END IF;
  IF pitacco_private.courier_payment_details(r,gross_value)->>'state' IS DISTINCT FROM 'paid' THEN RAISE EXCEPTION 'HISTORY_PAYMENT'; END IF;
  INSERT INTO public.orders(store_id,channel,source,status,preparation_status,gross,fees,request_id,receipt,created_at,accepted_at)
  VALUES(s,'99Food','99food','accepted','completed',gross_value,0,req,r,to_timestamp(ep),NULL) RETURNING id INTO created_id;
  SELECT * INTO STRICT saved FROM public.orders WHERE id=created_id;
  IF saved.status IS DISTINCT FROM 'accepted' OR saved.preparation_status IS DISTINCT FROM 'completed'
   OR saved.created_at IS DISTINCT FROM to_timestamp(ep) OR saved.accepted_at IS NOT NULL
   OR saved.gross IS DISTINCT FROM gross_value OR saved.receipt IS DISTINCT FROM r
   OR EXISTS(SELECT 1 FROM public.deliveries WHERE order_id=created_id)
   OR EXISTS(SELECT 1 FROM public.print_jobs WHERE order_id=created_id)
   OR EXISTS(SELECT 1 FROM pitacco_private.device_print_sources WHERE order_id=created_id)
   OR EXISTS(SELECT 1 FROM pitacco_private.merchant_push_outbox WHERE order_id=created_id)
   OR EXISTS(SELECT 1 FROM public.public_order_push_events WHERE order_id=created_id)
   OR EXISTS(SELECT 1 FROM public.pitacco_fiado_charges WHERE order_id=created_id)
  THEN RAISE EXCEPTION 'HISTORY_UNEXPECTED_SIDE_EFFECT'; END IF;
  INSERT INTO pitacco_private.food99_production_admissions(store_id,provider_order_id,request_id,order_id,event_digest)
  VALUES(s,oid,req,created_id,digest);
  UPDATE pitacco_private.food99_historical_recovery SET state='posted',posted_order_id=created_id WHERE store_id=s AND provider_order_id=oid;
  INSERT INTO public.operation_audit(store_id,order_id,action,details)
  VALUES(s,created_id,'99food_historical_recovered',jsonb_build_object('provider_status',600,'original_event_epoch',ep,'commission_base_cents',base_cents,'settlement_verified',false));
  inserted:=inserted+1;total_base:=total_base+base_cents;
 END LOOP;
 IF inserted<>3 OR own_count<>1 OR platform_count<>2 OR total_base<>8122 THEN RAISE EXCEPTION 'HISTORY_BATCH_TOTAL_CHANGED'; END IF;
 RETURN jsonb_build_object('posted',inserted,'base_cents',total_base,'own',own_count,'marketplace',platform_count);
END $post$;
REVOKE ALL ON FUNCTION pg_temp.food99_post_history(jsonb) FROM PUBLIC;
