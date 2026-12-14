-- Disposable fixture: audited native completion and partner functions before patch.
create table pitacco_private.food99_production_actions(order_id uuid,action text,state text,provider_status integer);
create table pitacco_private.food99_production_partner_status(order_id uuid primary key,provider_timestamp bigint,provider_delivery_status integer,provider_order_status integer,state text,observed_at timestamptz default clock_timestamp());
create or replace function pitacco_private.food99_production_complete_native(
 p_external text,p_request uuid,p_event bigint,p_observed bigint
) returns text language plpgsql security invoker set search_path='' as $complete$
declare s constant uuid:='8732707e-e0e4-47af-b930-3e7d2d9042b9';
 o public.orders%rowtype; cutoff timestamptz;
begin
 if p_external is null or p_external!~'^[1-9][0-9]{0,18}$' or p_request is null
 or p_event is null or p_event<=0 or p_event>extract(epoch from clock_timestamp())+30
 or p_observed is null or p_observed not between extract(epoch from clock_timestamp())-30 and extract(epoch from clock_timestamp())+5
 then return 'review';end if;
 select cutover_at into cutoff from pitacco_private.food99_production_pilot
 where store_id=s and enabled and partner_status_enabled for share;
 if not found then return 'disabled';end if;
 if p_event<extract(epoch from cutoff) then return 'review';end if;
 select p.* into o from public.orders p join pitacco_private.food99_production_admissions a
 on a.order_id=p.id and a.store_id=p.store_id and a.request_id=p.request_id
 where a.store_id=s and a.provider_order_id=p_external and a.request_id=p_request
 and p.source='99food' and p.created_at>=cutoff and p.receipt->>'external_order_id'=p_external
 and pitacco_private.food99_native_financial_basis(p.receipt) is not null for update of p;
 if not found then return 'not_admitted';end if;
 if o.status='accepted' and o.preparation_status='completed' and o.receipt->'provider_status'='600'::jsonb
 then return 'duplicate';end if;
 if o.status not in ('pending','accepted') or o.preparation_status='completed'
 or o.receipt->'provider_status' not in ('100'::jsonb,'200'::jsonb,'400'::jsonb,'500'::jsonb)
 or exists(select 1 from public.deliveries d where d.order_id=o.id)
 or exists(select 1 from pitacco_private.food99_production_actions j where j.order_id=o.id and j.action='cancel' and j.state in ('reserved','acknowledged'))
 then return 'review';end if;
 update public.orders set status='accepted',preparation_status='completed',
 accepted_at=coalesce(accepted_at,clock_timestamp()),
 receipt=receipt||jsonb_build_object('provider_status',600,'provider_native_completion_confirmed_at',clock_timestamp())
 where id=o.id;
 update pitacco_private.food99_production_actions set state='review',provider_status=600
 where order_id=o.id and state='queued';
 insert into public.operation_audit(store_id,order_id,action,details)
 values(s,o.id,'99food_production_native_completed',jsonb_build_object('provider_status',600,'official_observed_epoch',p_observed));
 return 'advance';
end $complete$;
revoke all on function pitacco_private.food99_production_complete_native(text,uuid,bigint,bigint) from public,anon,authenticated,service_role;

-- Trusted host only: caller verifies event integrity and reads official detail.
-- Order lock serializes snapshots; no orders, deliveries, payments or routes
-- are modified. The order must already have a reviewed production admission.
create or replace function pitacco_private.food99_production_record_partner(
 p_external text,p_request uuid,p_event bigint,p_delivery integer,p_status integer,p_observed bigint
) returns text language plpgsql security invoker set search_path='' as $partner$
declare s constant uuid:='8732707e-e0e4-47af-b930-3e7d2d9042b9';
 oid uuid; previous pitacco_private.food99_production_partner_status%rowtype;
 next_state text; terminal boolean; was_terminal boolean; cutoff timestamptz;
begin
 if p_external is null or p_external!~'^[1-9][0-9]{0,18}$' or p_request is null
 or p_event is null or p_event<=0 or p_event>extract(epoch from clock_timestamp())+30
 or p_observed is null or p_observed not between extract(epoch from clock_timestamp())-30 and extract(epoch from clock_timestamp())+5
 or p_delivery is null or p_delivery not in (120,130,140,150,160,170,180,190)
 or p_status is null or p_status not in (100,200,400,500,600,901,902,903,921,922,923,941,942,943,944,945,946,961,971,981)
 then return 'review';end if;
 select cutover_at into cutoff from pitacco_private.food99_production_pilot
 where store_id=s and enabled and partner_status_enabled for share;
 if not found then return 'disabled';end if;
 if p_event<extract(epoch from cutoff) then return 'review';end if;
 select o.id into oid from public.orders o join pitacco_private.food99_production_admissions a
 on a.order_id=o.id and a.store_id=o.store_id and a.request_id=o.request_id
 where a.store_id=s and a.provider_order_id=p_external and a.request_id=p_request
 and o.source='99food' and o.created_at>=cutoff
 and o.receipt->>'external_order_id'=p_external and o.receipt->>'environment'='production'
 and o.receipt->>'logistics'='marketplace' and o.receipt->'is_test'='false'::jsonb
 and o.receipt->'test'='false'::jsonb and o.receipt->'provider_sandbox'='false'::jsonb
 and o.receipt->>'provider_app_id'='5764607618813790295'
 and o.receipt->>'provider_shop_id'='5764608224175853542'
 and o.receipt->>'provider_app_shop_id'=s::text for update of o;
 if not found then return 'not_admitted';end if;
 if p_status=600 and exists(select 1 from public.orders where id=oid and pitacco_private.food99_native_financial_basis(receipt) is not null) then
  if pitacco_private.food99_production_complete_native(p_external,p_request,p_event,p_observed) not in ('advance','duplicate') then
   return 'review';end if;
 end if;
 terminal:=p_status not in (100,200,400,500);
 next_state:=case when p_status=600 then 'delivered' when terminal then 'attention'
 else case p_delivery when 120 then 'courier_on_way' when 130 then 'courier_arrived'
 when 140 then 'in_delivery' when 150 then 'customer_arrived' when 160 then 'checking'
 when 180 then 'reassigning' else 'attention' end end;
 select * into previous from pitacco_private.food99_production_partner_status where order_id=oid;
 if found then
  was_terminal:=previous.provider_order_status not in (100,200,400,500);
  if was_terminal then
   if previous.provider_order_status=p_status then return 'duplicate';end if;
   return 'review';
  end if;
  if terminal then p_event:=greatest(p_event,previous.provider_timestamp);
  elsif p_event<previous.provider_timestamp then return 'stale';
  elsif p_event=previous.provider_timestamp then
   if previous.provider_order_status=p_status and previous.provider_delivery_status=p_delivery then return 'duplicate';end if;
   return 'review';
  end if;
 end if;
 insert into pitacco_private.food99_production_partner_status(order_id,provider_timestamp,provider_delivery_status,provider_order_status,state)
 values(oid,p_event,p_delivery,p_status,next_state)
 on conflict(order_id) do update set provider_timestamp=excluded.provider_timestamp,
 provider_delivery_status=excluded.provider_delivery_status,provider_order_status=excluded.provider_order_status,
 state=excluded.state,observed_at=clock_timestamp();
 return 'advance';
end $partner$;
revoke all on function pitacco_private.food99_production_record_partner(text,uuid,bigint,integer,integer,bigint) from public,anon,authenticated,service_role;


\ir 99food-native-terminal-independence-candidate.sql
begin;
do $native$
declare s constant uuid:='8732707e-e0e4-47af-b930-3e7d2d9042b9';
 req uuid:=gen_random_uuid(); ep bigint:=extract(epoch from clock_timestamp())::bigint;
 oid constant text:='991234567890011'; id1 uuid; r jsonb; v jsonb; result text;
begin
 update pitacco_private.food99_production_pilot set operational_admission_enabled=true where store_id=s;
 r:=jsonb_build_object('source','99food','environment','production','is_test',false,'test',false,'provider_sandbox',false,
 'provider_app_id','5764607618813790295','provider_shop_id','5764608224175853542','provider_app_shop_id',s::text,
 'external_order_id',oid,'display_number','9011','external_order_number','9011','provider_status',100,'logistics','marketplace',
 'provider_operational_verified',true,'provider_finance_state','unreconciled','provider_payment_review',true,
 'provider_settlement_unverified',true,'payment_status','unknown','payment',null,'payment_online',null,
 'payment_on_delivery',null,'collect_on_delivery',null,'amount_to_collect',null,
 'items',jsonb_build_array(jsonb_build_object('name','Synthetic item','quantity',1)));
 v:=pitacco_private.food99_production_admit_operational(s,req,repeat('1',64),ep,r);
 id1:=(v->>'order_id')::uuid;
 select receipt into r from public.orders where id=id1;
 if not pitacco_private.food99_native_completion_eligible(id1,s,req,r)
 or pitacco_private.food99_native_completion_eligible(gen_random_uuid(),s,req,r)
 or pitacco_private.food99_native_completion_eligible(id1,s,gen_random_uuid(),r)
 or pitacco_private.food99_native_completion_eligible(id1,s,req,r||'{"logistics":"loja"}'::jsonb)
 then raise exception 'NATIVE_ELIGIBILITY_SCOPE';end if;
 insert into public.deliveries(order_id) values(id1);
 result:=pitacco_private.food99_production_complete_native(oid,req,ep,ep);
 if result is distinct from 'review' then raise exception 'NATIVE_LOCAL_DELIVERY_GUARD';end if;
 delete from public.deliveries where order_id=id1;
 insert into pitacco_private.food99_production_actions(order_id,action,state) values(id1,'cancel','reserved');
 result:=pitacco_private.food99_production_complete_native(oid,req,ep,ep);
 if result is distinct from 'review' then raise exception 'NATIVE_CANCEL_GUARD';end if;
 delete from pitacco_private.food99_production_actions where order_id=id1;
 result:=pitacco_private.food99_production_record_partner(oid,req,ep,140,600,ep);
 if result is distinct from 'advance' then raise exception 'NATIVE_TERMINAL_NOT_ADVANCED';end if;
 if not exists(select 1 from public.orders where id=id1 and status='accepted' and preparation_status='completed'
 and gross is null and fees is null and receipt->'provider_status'='600'::jsonb
 and receipt->>'provider_finance_state'='unreconciled') then raise exception 'NATIVE_TERMINAL_ACCOUNTING_CHANGED';end if;
 if pitacco_private.food99_production_complete_native(oid,req,ep,ep) is distinct from 'duplicate' then raise exception 'NATIVE_TERMINAL_DEDUP';end if;
 if exists(select 1 from public.deliveries) or exists(select 1 from public.print_jobs) then raise exception 'NATIVE_TERMINAL_SIDE_EFFECT';end if;
 if has_function_privilege('authenticated','pitacco_private.food99_native_completion_eligible(uuid,uuid,uuid,jsonb)','EXECUTE') then raise exception 'NATIVE_HELPER_EXPOSED';end if;

 -- A second native order validates payment before completion, then posts
 -- the final native base without treating it as merchant settlement.
 req:=gen_random_uuid();
 r:=r||'{"external_order_id":"991234567890012","external_order_number":"9012","display_number":"9012"}'::jsonb;
 v:=pitacco_private.food99_production_admit_operational(s,req,repeat('2',64),ep,r);
 id1:=(v->>'order_id')::uuid;
 v:=pitacco_private.food99_verify_operational_payment(jsonb_build_object(
 'store_id',s,'provider_order_id','991234567890012','request_id',req,'event_digest',repeat('2',64),
 'observed_epoch',ep,'provider_status',100,'accounting_authorized',false,'database_write_allowed',false,
 'payment_patch',jsonb_build_object('payment','PIX','payment_status','paid','payment_online',true,
 'payment_on_delivery',false,'collect_on_delivery',false,'amount_to_collect',0,'provider_platform_payment_on_delivery',false,
 'provider_pay_channel',212,'provider_payment_review',false,'provider_operational_payment_verified',true)));
 if v->>'status' is distinct from 'verified' then raise exception 'NATIVE_OPERATIONAL_PAYMENT';end if;
 if pitacco_private.food99_production_complete_native('991234567890012',req,ep,ep) is distinct from 'advance'
 then raise exception 'NATIVE_FINISH_WITH_VERIFIED_PAYMENT';end if;
 v:=pitacco_private.food99_claim_finance_reconciliation();
 if v#>>'{admission,request_id}' is distinct from req::text then raise exception 'NATIVE_FINAL_QUEUE';end if;
 v:=pitacco_private.food99_finalize_completed_finance(jsonb_build_object('store_id',s,'provider_order_id','991234567890012',
 'request_id',req,'event_digest',repeat('2',64),'observed_epoch',ep,'provider_status',600,'database_write_allowed',false,
 'merchant_settlement_cents',null,'mode','marketplace','subtotal_cents',3000,'discount_cents',500,'delivery_discount_cents',200,
 'freight_cents',null,'service_cents',null,'store_freight_cents',400,'customer_total_cents',null,'base_cents',1900,'gross_cents',1900));
 if v->>'status' is distinct from 'verified' then raise exception 'NATIVE_FINAL_RECONCILIATION';end if;
 if not exists(select 1 from public.orders where id=id1 and gross=19 and fees=0
 and status='accepted' and preparation_status='completed' and receipt->>'provider_finance_state'='verified'
 and receipt->'total'='null'::jsonb and receipt->'provider_settlement_unverified'='true'::jsonb
 and pitacco_private.food99_native_financial_basis(receipt)=1900)
 then raise exception 'NATIVE_FINAL_BASIS_OR_SETTLEMENT';end if;
end $native$;
set constraints all immediate;
rollback;
select 'NATIVE_TERMINAL_INDEPENDENCE_FIXTURE_OK';
