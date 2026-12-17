-- CLONE ONLY. Run within BEGIN/ROLLBACK after both 3B rehearsal packages.
-- Three synthetic authorized accounts, normal/operational/recovery admission.
DO $pre$
BEGIN
 IF current_setting('pitacco.multilojas_rehearsal',true) IS DISTINCT FROM 'isolated'
 OR EXISTS(SELECT 1 FROM public.orders)
 OR EXISTS(SELECT 1 FROM pitacco_private.marketplace_connections_v2)
 THEN RAISE EXCEPTION 'EMPTY_ISOLATED_CLONE_REQUIRED'; END IF;
END $pre$;
SET LOCAL plpgsql.check_asserts=on;
ALTER TABLE pitacco_private.marketplace_intake_rollout_v2 DROP CONSTRAINT multilojas_stage2_hold;
ALTER TABLE pitacco_private.marketplace_99food_scope_v2 DROP CONSTRAINT multilojas_stage2_hold;
ALTER TABLE pitacco_private.marketplace_99food_runtime_v2 DROP CONSTRAINT multilojas_stage2_hold;
do $operational$
declare a uuid:=gen_random_uuid(); manager uuid:=gen_random_uuid(); c uuid; o uuid; req uuid; ext text; other_store uuid:=gen_random_uuid();
 ts bigint:=floor(extract(epoch from clock_timestamp()))::bigint; r jsonb; p jsonb; result jsonb; i integer; q uuid; original jsonb; rev uuid; old_count bigint; reprint_req uuid; pending_partner uuid; other_c uuid; cancel_req uuid; cancel_ext text;
begin
 insert into auth.users(id,email) values(manager,manager::text||'@example.invalid');
 insert into public.stores(id,name,delivery_mode,dispatch_mode,latitude,longitude) values(a,'Synthetic operational parity','propria','manual',-22.75,-43.43);
 insert into public.store_members(store_id,user_id,role) values(a,manager,'gestor');
 insert into pitacco_private.commercial_contracts(store_id,revision,plan_code,effective_from,terms,assigned_by)
 select a,v.revision,'free',(now() at time zone 'America/Sao_Paulo')::date-7,x,manager
 from pitacco_private.plan_catalog_versions v cross join lateral jsonb_array_elements(v.plans) x
 where v.revision=(select revision from public.pitacco_plan_catalog_signal where singleton) and x->>'code'='free';
 update public.acceptance_settings set enabled=true,mode='automatic' where store_id=a and source='99food';
 if not found then insert into public.acceptance_settings(store_id,source,enabled,mode) values(a,'99food',true,'automatic');end if;
 insert into public.print_sectors(store_id,sector,printer,width,copies,enabled,sources)
 values(a,'fixture-marketplace','CI',80,1,true,array['99food']::text[]);
 insert into pitacco_private.marketplace_intake_rollout_v2(store_id,provider,enabled) values(a,'99food',true);
 for i in 1..3 loop
  insert into pitacco_private.marketplace_connections_v2(store_id,provider,environment,external_shop_id,slot)
  values(a,'99food','production',(9000000000000000800+i)::text,i) returning id into c;
  perform pitacco_private.marketplace_99food_stage_verified_v2(a,c,'9000000000000000800','operational-fixture-'||i,(9000000000000000800+i)::text,'Brand '||i);
  update pitacco_private.marketplace_99food_scope_v2 set enabled=true where connection_id=c;
  insert into pitacco_private.marketplace_99food_runtime_v2(connection_id,admission_enabled,native_enabled,partner_enabled,actions_enabled,print_enabled,cutover_at)
  values(c,true,true,true,true,true,now()-interval '1 minute');
  assert (select operational_admission_enabled from pitacco_private.marketplace_99food_runtime_v2 where connection_id=c);
  ext:=(9000000000000000900+i)::text;req:=gen_random_uuid();
  r:=jsonb_build_object('source','99food','environment','production','is_test',false,'test',false,'provider_sandbox',false,
   'provider_app_id','9000000000000000800','provider_shop_id',(9000000000000000800+i)::text,'provider_app_shop_id','operational-fixture-'||i,
   'external_order_id',ext,'display_number','99','external_order_number','99','logistics','marketplace','provider_status',100,
   'provider_operational_verified',true,'provider_finance_state','unreconciled','provider_payment_review',true,'provider_settlement_unverified',true,
   'payment_status','unknown','items','[{"name":"Fixture","quantity":1,"unit_price":39.90,"total":39.90,"modifiers":[]}]'::jsonb);
  -- Default capability is not authorization: verify each independent gate.
  begin
   perform pitacco_private.marketplace_99food_admit_operational_v2(c,other_store,req,(md5('fixture-event:'||req::text)||md5('fixture-proof:'||req::text)),ts,r);
   raise exception 'Cross-store operational admission succeeded';
  exception when raise_exception then if sqlerrm<>'99FOOD_OPERATIONAL_DISABLED' then raise;end if;end;
  update pitacco_private.marketplace_99food_scope_v2 set enabled=false where connection_id=c;
  begin
   perform pitacco_private.marketplace_99food_admit_operational_v2(c,a,req,(md5('fixture-event:'||req::text)||md5('fixture-proof:'||req::text)),ts,r);
   raise exception 'Disabled scope operational admission succeeded';
  exception when raise_exception then if sqlerrm<>'99FOOD_OPERATIONAL_DISABLED' then raise;end if;end;
  update pitacco_private.marketplace_99food_scope_v2 set enabled=true where connection_id=c;
  update pitacco_private.marketplace_99food_runtime_v2 set admission_enabled=false where connection_id=c;
  begin
   perform pitacco_private.marketplace_99food_admit_operational_v2(c,a,req,(md5('fixture-event:'||req::text)||md5('fixture-proof:'||req::text)),ts,r);
   raise exception 'Unreleased runtime operational admission succeeded';
  exception when raise_exception then if sqlerrm<>'99FOOD_OPERATIONAL_DISABLED' then raise;end if;end;
  update pitacco_private.marketplace_99food_runtime_v2 set admission_enabled=true where connection_id=c;
  update pitacco_private.marketplace_intake_rollout_v2 set enabled=false where store_id=a and provider='99food';
  begin
   perform pitacco_private.marketplace_99food_admit_operational_v2(c,a,req,(md5('fixture-event:'||req::text)||md5('fixture-proof:'||req::text)),ts,r);
   raise exception 'Disabled rollout operational admission succeeded';
  exception when raise_exception then if sqlerrm<>'99FOOD_OPERATIONAL_DISABLED' then raise;end if;end;
  update pitacco_private.marketplace_intake_rollout_v2 set enabled=true where store_id=a and provider='99food';
  -- Emergency stop is tested only on the last account. The first two
  -- succeed with the default, without any explicit operational enable.
  if i=3 then
   update pitacco_private.marketplace_99food_runtime_v2 set operational_admission_enabled=false where connection_id=c;
   begin
    perform pitacco_private.marketplace_99food_admit_operational_v2(c,a,req,(md5('fixture-event:'||req::text)||md5('fixture-proof:'||req::text)),ts,r);
    raise exception 'Disabled operational admission succeeded';
   exception when raise_exception then if sqlerrm<>'99FOOD_OPERATIONAL_DISABLED' then raise;end if;end;
   update pitacco_private.marketplace_99food_runtime_v2 set operational_admission_enabled=true where connection_id=c;
  end if;
  result:=pitacco_private.marketplace_99food_admit_operational_v2(c,a,req,(md5('fixture-event:'||req::text)||md5('fixture-proof:'||req::text)),ts,r);
  assert result->>'status'='admitted';
  o:=(result->>'order_id')::uuid;
  assert (select gross is null and fees is null and receipt->>'marketplace_connection_id'=c::text from public.orders where id=o);
  assert pitacco_private.marketplace_99food_admit_operational_v2(c,a,req,(md5('fixture-event:'||req::text)||md5('fixture-proof:'||req::text)),ts,r)->>'status'='duplicate';
  assert (select pitacco_private.commission_product_base_by_source('99food',receipt) is null from public.orders where id=o);

  assert not exists(select 1 from public.deliveries where order_id=o);
  assert not exists(select 1 from public.print_jobs where order_id=o);
  assert (select count(*)=1 from pitacco_private.marketplace_order_identity_v2 where order_id=o and connection_id=c);
  begin
   update public.orders set gross=42 where id=o;
   raise exception 'Unknown finance became invented gross';
  exception when check_violation then null;end;
  -- Verified already-accepted recovery (no synthetic provider POST).
  req:=gen_random_uuid();
  r:=r||jsonb_build_object('external_order_id',(9000000000000001000+i)::text,
   'provider_status',200,'provider_recovery_observed_epoch',ts);
  result:=pitacco_private.marketplace_99food_admit_operational_v2(c,a,req,(md5('fixture-event:'||req::text)||md5('fixture-proof:'||req::text)),ts,r);
  assert result->>'status'='admitted';
  o:=(result->>'order_id')::uuid;
  assert (select status='accepted' and preparation_status='preparing' and gross is null and fees is null from public.orders where id=o);
  -- Ordinary own cash receipt follows exactly the current verified admission rules.
  r:='{"source":"99food","environment":"production","is_test":false,"test":false,"provider_sandbox":false,"provider_app_id":"5764607618813790295","provider_shop_id":"5764608224175853542","provider_app_shop_id":"8732707e-e0e4-47af-b930-3e7d2d9042b9","external_order_id":"9000000000000000001","display_number":"12","external_order_number":"12","provider_status":100,"logistics":"loja","customer":"Cliente sintético","address":"Endereço sintético","provider_dispatch":{"latitude":-22.74,"longitude":-43.42},"items":[{"name":"Item","quantity":2,"unit_price":14,"total":30,"modifiers":[{"name":"Complemento","quantity":1,"unit_price":1,"total":2,"modifiers":[]}]}],"subtotal":30,"discount":0,"delivery_fee_customer":3,"provider_service_fee":1.5,"total":34.5,"payment":"CASH","payment_status":"pending","payment_on_delivery":true,"collect_on_delivery":true,"amount_to_collect":34.5,"change_for":50,"provider_payment_review":false,"provider_settlement_unverified":true}'::jsonb||jsonb_build_object('provider_app_id','9000000000000000800','provider_shop_id',(9000000000000000800+i)::text,
   'provider_app_shop_id','operational-fixture-'||i,'external_order_id',(9000000000000001100+i)::text);
  req:=gen_random_uuid();
  begin
   perform pitacco_private.marketplace_99food_admit_v2(c,a,req,(md5('fixture-event:'||req::text)||md5('fixture-proof:'||req::text)),ts,r||'{"provider_shop_id":"1"}'::jsonb);
   raise exception 'Wrong shop accepted';
  exception when raise_exception then if sqlerrm<>'99FOOD_PRODUCTION_RECEIPT' then raise;end if;end;
  result:=pitacco_private.marketplace_99food_admit_v2(c,a,req,(md5('fixture-event:'||req::text)||md5('fixture-proof:'||req::text)),ts,r);
  assert result->>'status'='admitted';
  o:=(result->>'order_id')::uuid;
  assert (select gross=34.5 and status='pending' and receipt->>'marketplace_connection_id'=c::text from public.orders where id=o);
  assert pitacco_private.marketplace_99food_admit_v2(c,a,req,(md5('fixture-event:'||req::text)||md5('fixture-proof:'||req::text)),ts,r)->>'status'='duplicate';
  assert not exists(select 1 from public.deliveries where order_id=o);
  assert not exists(select 1 from public.print_jobs where order_id=o);
  -- Native, unknown-finance admission can be cancelled by official evidence;
  -- same reconciliation body as the principal, no invented refund.
  select id,request_id,receipt->>'external_order_id' into strict pending_partner,cancel_req,cancel_ext
   from public.orders where store_id=a and receipt->>'marketplace_connection_id'=c::text
   and receipt->>'logistics'='marketplace' and status='pending';
  assert pitacco_private.marketplace_99food_reconcile_cancel_v2(c,a,cancel_ext,cancel_req,921,ts)->>'status'='cancelled';
  assert pitacco_private.marketplace_99food_reconcile_cancel_v2(c,a,cancel_ext,cancel_req,921,ts)->>'status'='duplicate';
  assert (select status='cancelled' and gross is null and fees is null and receipt->'provider_refund_review_required'='true'::jsonb from public.orders where id=pending_partner);
  assert not exists(select 1 from public.deliveries where order_id=pending_partner);
  -- The remaining pending order in this account is selected, never another account's.
  assert pitacco_private.marketplace_99food_enqueue_auto_v2(c,a)->>'status'='queued';
  select id into strict q from pitacco_private.food99_production_actions where order_id=o and action='confirm';
  assert (select actor_id is null from pitacco_private.food99_production_actions where id=q);
  assert not pitacco_private.marketplace_99food_action_reserve_v2(q,gen_random_uuid(),a);
  assert pitacco_private.marketplace_99food_action_reserve_v2(q,c,a);
  assert pitacco_private.marketplace_99food_action_can_send_v2(q,c,a,true);
  assert pitacco_private.marketplace_99food_action_record_v2(q,c,a,'acknowledged',0);
  assert pitacco_private.marketplace_99food_action_commit_v2(q,c,a,200);
  assert (select status='accepted' and preparation_status='preparing' from public.orders where id=o);
  assert exists(select 1 from public.print_jobs where order_id=o and receipt->>'marketplace_connection_id'=c::text);
  select receipt->'marketplace_identity' into original from public.orders where id=o;
  assert not exists(select 1 from public.print_jobs where order_id=o and receipt->'marketplace_identity' is distinct from original);
  select revision into strict rev from pitacco_private.marketplace_brand_current_v2 where connection_id=c;
  perform pitacco_private.marketplace_brand_save_v2(a,c,rev,'Nova marca '||i,'keep',null);
  select count(*) into old_count from public.print_jobs where order_id=o;
  reprint_req:=gen_random_uuid();
  perform set_config('request.jwt.claim.sub',manager::text,true);
  perform public.reprint_order(o,reprint_req,'Synthetic multilojas reprint');
  perform set_config('request.jwt.claim.sub','',true);
  assert (select count(*) from public.print_jobs where order_id=o)>old_count;
  assert exists(select 1 from public.print_jobs where order_id=o and request_id=reprint_req and receipt->'marketplace_identity'=original);
  assert not exists(select 1 from public.print_jobs where order_id=o and receipt->'marketplace_identity' is distinct from original);
  raise notice 'CONTA_%_IMPRESSAO_REIMPRESSAO_MARCA_OK',i;
 end loop;
 assert (select count(*)=9 from public.orders where store_id=a);
 assert (select count(distinct event_digest)=9 from pitacco_private.food99_production_admissions where store_id=a);
 assert (select count(*)=6 from pitacco_private.marketplace_99food_operational_finance_v2 where store_id=a and state='unreconciled');
 assert (select count(*)=9 from pitacco_private.marketplace_order_identity_v2 where store_id=a);
 assert not exists(select 1 from public.deliveries where store_id=a);
 assert (select count(distinct order_id)=3 from public.print_jobs where store_id=a);
end $operational$;
SET CONSTRAINTS ALL IMMEDIATE;
SELECT 'THREE_99FOOD_PRINT_REPRINT_SCENARIOS_OK' AS result;
