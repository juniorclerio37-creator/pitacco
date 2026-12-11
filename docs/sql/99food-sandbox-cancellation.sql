-- Staged cancellation reconciliation. Only the trusted VPS worker may call
-- these functions after a fresh authenticated provider read. No refund,
-- payout, stock credit or provider cancellation POST is requested here.
begin;
create table if not exists pitacco_private.food99_cancellation_proofs(
 order_id uuid primary key references public.orders(id),
 store_id uuid not null references public.stores(id),
 inbox_id bigint not null,
 provider_order_id text not null,
 provider_status integer not null check(provider_status in (901,902,903,921,922,923,941,942,943,944,945,946,961,971,981)),
 confirmed_at timestamptz not null default clock_timestamp(),
 unique(store_id,inbox_id)
);
alter table pitacco_private.food99_cancellation_proofs enable row level security;
revoke all on pitacco_private.food99_cancellation_proofs from public,anon,authenticated,service_role;

-- Private transaction core. Apply only to the exact enrolled sandbox order.
create or replace function pitacco_private.food99_apply_cancellation(
 p_store uuid,p_order uuid,p_request uuid,p_external text,p_inbox bigint,p_expected integer,p_status integer
) returns jsonb language plpgsql security invoker set search_path='' as $cancel$
declare o public.orders%rowtype; collected_ids uuid[];
begin
 if p_inbox is null or p_inbox<=0 or p_expected is null or p_expected not in (100,200,400,500)
 or p_status is null or p_status not in (901,902,903,921,922,923,941,942,943,944,945,946,961,971,981)
 then return jsonb_build_object('status','review');end if;
 select * into o from public.orders where id=p_order and store_id=p_store for update;
 if not found or o.source is distinct from '99food' or o.request_id is distinct from p_request
 or o.receipt->>'external_order_id' is distinct from p_external or o.receipt->>'logistics' is distinct from 'loja'
 or o.receipt->'is_test' is distinct from 'true'::jsonb or o.receipt->'test' is distinct from 'true'::jsonb
 or o.receipt->'provider_sandbox' is distinct from 'true'::jsonb or o.receipt->>'environment' is distinct from 'sandbox'
 then return jsonb_build_object('status','review');end if;
 if exists(select 1 from pitacco_private.food99_cancellation_proofs p where p.order_id=o.id and p.store_id=p_store
 and p.provider_order_id=p_external and p.provider_status=p_status) and o.status='cancelled'
 then return jsonb_build_object('status','duplicate');end if;
 if o.status not in ('pending','accepted') or o.preparation_status='completed'
 or o.receipt->'provider_status' is distinct from to_jsonb(p_expected)
 or exists(select 1 from pitacco_private.food99_action_journal j where j.order_id=o.id and j.state not in ('committed','invalid_code'))
 then return jsonb_build_object('status','review');end if;
 perform 1 from public.deliveries d where d.order_id=o.id and d.store_id=o.store_id order by d.id for update;
 if exists(select 1 from public.deliveries d where d.order_id=o.id and
 (d.store_id is distinct from o.store_id or d.source is distinct from '99food' or d.logistics_provider is distinct from 'loja'
 or d.status='entregue' or d.delivery_code_verified_at is not null
 or (d.collected_at is not null and not exists(select 1 from public.couriers c where c.id=d.courier_id and c.store_id=d.store_id and c.fleet_type='propria'))))
 then return jsonb_build_object('status','review');end if;
 select coalesce(array_agg(d.id),'{}'::uuid[]) into collected_ids
 from public.deliveries d where d.order_id=o.id and d.store_id=o.store_id and d.collected_at is not null;
 insert into pitacco_private.food99_cancellation_proofs(order_id,store_id,inbox_id,provider_order_id,provider_status)
 values(o.id,o.store_id,p_inbox,p_external,p_status);
 -- The existing order cancellation, own return and push triggers handle the
 -- physical package. Ensure their effects are present before committing.
 update public.orders set status='cancelled',
 receipt=receipt||jsonb_build_object('provider_status',p_status,'provider_cancel_confirmed_at',clock_timestamp(),'provider_refund_review_required',true)
 where id=o.id;
 update public.deliveries set status='cancelada',updated_at=clock_timestamp()
 where order_id=o.id and store_id=o.store_id and status not in ('entregue','cancelada');
 if exists(select 1 from unnest(collected_ids) x(id) where not exists(
 select 1 from pitacco_private.own_delivery_returns r where r.delivery_id=x.id and r.order_id=o.id and r.store_id=o.store_id
 and r.reason='customer_cancelled' and r.state in ('returning','at_store','received')))
 then raise exception '99FOOD_RETURN_NOT_PRESERVED';end if;
 insert into public.operation_audit(store_id,order_id,action,details)
 values(o.store_id,o.id,'99food_sandbox_cancel_confirmed',jsonb_build_object('inbox_id',p_inbox,'provider_status',p_status,'refund_review_required',true));
 return jsonb_build_object('status','cancelled');
end $cancel$;

-- Runtime entry point: bind the write to the real authenticated inbox,
-- current credential revision and explicitly enabled sandbox enrollment.
create or replace function pitacco_private.food99_reconcile_cancel_event(
 p_store uuid,p_app text,p_shop text,p_app_shop text,p_revision integer,
 p_inbox bigint,p_digest text,p_order uuid,p_request uuid,p_external text,p_expected integer,p_status integer
) returns jsonb language plpgsql security invoker set search_path='' as $event$
declare result jsonb;
begin
 if p_store is distinct from '1481c0c6-5b87-4737-9d1a-96ae5c1615d9'::uuid
 or p_app is distinct from '5764607563784521776' or p_shop is distinct from '5764620088700830453'
 or p_app_shop is distinct from '10001' or p_revision is distinct from 3 then
 return jsonb_build_object('status','review');end if;
 perform 1 from pitacco_99food_sandbox.account a where a.store_id=p_store and a.app_id=p_app and a.shop_id=p_shop
 and a.app_shop_id=p_app_shop and a.revision=p_revision and a.enabled for update;
 if not found or not exists(select 1 from pitacco_99food_sandbox.enrollment where store_id=p_store)
 or not exists(select 1 from pitacco_private.food99_intake_pilots where store_id=p_store and enabled and p_inbox>baseline_id)
 or not exists(select 1 from pitacco_99food_sandbox.inbox where id=p_inbox and store_id=p_store and app_id=p_app
 and app_shop_id=p_app_shop and revision=p_revision and digest=p_digest and event_type='orderCancel' and disposition='quarantined')
 then return jsonb_build_object('status','review');end if;
 result:=pitacco_private.food99_apply_cancellation(p_store,p_order,p_request,p_external,p_inbox,p_expected,p_status);
 return result;
end $event$;
revoke all on function pitacco_private.food99_apply_cancellation(uuid,uuid,uuid,text,bigint,integer,integer),
 pitacco_private.food99_reconcile_cancel_event(uuid,text,text,text,integer,bigint,text,uuid,uuid,text,integer,integer)
 from public,anon,authenticated,service_role;
commit;
