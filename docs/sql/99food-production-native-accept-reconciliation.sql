-- Reconcile native partner orders from fresh authenticated provider detail.
-- Never claim a provider POST was acknowledged if it was not sent.
begin;
create or replace function pitacco_private.food99_reconcile_native_accept(
 p_external text,p_request uuid,p_status integer,p_observed bigint
) returns text language plpgsql security invoker set search_path='' as $body$
declare o public.orders%rowtype;
 s constant uuid:='8732707e-e0e4-47af-b930-3e7d2d9042b9';
begin
 if p_external is null or p_external!~'^[1-9][0-9]{0,18}$' or p_request is null
 or p_status is null or p_status not in (200,400,500)
 or p_observed is null or p_observed not between extract(epoch from clock_timestamp())-30 and extract(epoch from clock_timestamp())+5
 then return 'review';end if;
 select p.* into o from public.orders p
 join pitacco_private.food99_production_admissions a on a.order_id=p.id and a.store_id=p.store_id and a.request_id=p.request_id
 join pitacco_private.food99_production_pilot g on g.store_id=p.store_id and g.enabled and g.partner_status_enabled and p.created_at>=g.cutover_at
 where p.store_id=s and p.source='99food' and a.provider_order_id=p_external and p.request_id=p_request
 and p.receipt->>'external_order_id'=p_external and p.receipt->>'environment'='production'
 and p.receipt->>'logistics'='marketplace' and p.receipt->'is_test'='false'::jsonb
 and p.receipt->'test'='false'::jsonb and p.receipt->'provider_sandbox'='false'::jsonb
 and p.receipt->>'provider_app_id'='5764607618813790295'
 and p.receipt->>'provider_shop_id'='5764608224175853542'
 and p.receipt->>'provider_app_shop_id'=s::text for update of p;
 if not found then return 'not_admitted';end if;
 if o.status='accepted' and o.receipt->'provider_status'=to_jsonb(p_status) then return 'duplicate';end if;
 if o.status is distinct from 'pending' or o.preparation_status is distinct from 'preparing'
 or o.receipt->'provider_status' is distinct from '100'::jsonb
 or exists(select 1 from public.deliveries d where d.order_id=o.id)
 or exists(select 1 from pitacco_private.food99_production_actions j where j.order_id=o.id
 and (j.state in ('reserved','acknowledged','uncertain') or j.action<>'confirm'))
 then return 'review';end if;
 update public.orders set status='accepted',
 preparation_status=case when p_status=200 then 'preparing' else 'ready' end,
 accepted_at=coalesce(accepted_at,clock_timestamp()),
 receipt=receipt||jsonb_build_object('provider_status',p_status,
 'provider_accept_confirmed_at',clock_timestamp(),
 'provider_external_accept_reconciled',true,
 'provider_recovered_accepted',p_status=200 and o.created_at>=clock_timestamp()-interval '5 minutes')
 where id=o.id;
 update pitacco_private.food99_production_actions set state='review',provider_status=p_status
 where order_id=o.id and action='confirm' and state='queued';
 insert into public.operation_audit(store_id,order_id,action,details)
 values(s,o.id,'99food_production_external_accept_reconciled',jsonb_build_object('provider_status',p_status,'official_observed_epoch',p_observed,'provider_post_sent',false));
 return 'advance';
end $body$;
revoke all on function pitacco_private.food99_reconcile_native_accept(text,uuid,integer,bigint) from public,anon,authenticated,service_role;
-- Fresh authenticated partner events already supply the scoped status and observation.
do $patch$
declare f text;
 needle text:=$old$ if p_status=600 and exists(select 1 from public.orders where id=oid$old$;
 replacement text:=$new$ if p_status in (200,400,500) then
  perform pitacco_private.food99_reconcile_native_accept(p_external,p_request,p_status,p_observed);
 end if;
 if p_status=600 and exists(select 1 from public.orders where id=oid$new$;
begin
 select pg_get_functiondef('pitacco_private.food99_production_record_partner(text,uuid,bigint,integer,integer,bigint)'::regprocedure) into f;
 if strpos(f,replacement)=0 then
  if strpos(f,needle)=0 then raise exception '99FOOD_PARTNER_RECONCILIATION_UNEXPECTED';end if;
  execute replace(f,needle,replacement);
 end if;
 -- A reconciled, never-sent confirmation is not an unresolved provider write.
 select pg_get_functiondef('pitacco_private.food99_production_enqueue(uuid,uuid,text,integer,text)'::regprocedure) into f;
 needle:=$old$where a.order_id=o.id and a.state<>'committed')$old$;
 replacement:=$new$where a.order_id=o.id and a.state<>'committed'
 and not (a.action='confirm' and a.state='review' and a.reserved_at is null
 and a.acknowledged_at is null and o.receipt->'provider_external_accept_reconciled'='true'::jsonb))$new$;
 if strpos(f,replacement)=0 then
  if strpos(f,needle)=0 then raise exception '99FOOD_ENQUEUE_RECONCILIATION_UNEXPECTED';end if;
  execute replace(f,needle,replacement);
 end if;
end $patch$;
commit;
