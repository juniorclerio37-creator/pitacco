-- Reconcile fresh official stage evidence without inventing a POST acknowledgement.
begin;
set local lock_timeout='4s';
create or replace function pitacco_private.food99_reconcile_external_stage(p_external text,p_request uuid,p_status integer,p_observed bigint)
returns text language plpgsql security invoker set search_path='' as $body$
declare o public.orders%rowtype; act text; s constant uuid:='8732707e-e0e4-47af-b930-3e7d2d9042b9';
begin
 if session_user<>'postgres' or current_user<>'postgres'
 or p_external is null or p_external!~'^[1-9][0-9]{0,18}$' or p_request is null
 or p_status is null or p_status not in (200,400,500)
 or p_observed is null or p_observed not between extract(epoch from clock_timestamp())-30 and extract(epoch from clock_timestamp())+5 then return 'review';end if;
 select p.* into o from public.orders p
 join pitacco_private.food99_production_admissions a on a.order_id=p.id and a.store_id=p.store_id and a.request_id=p.request_id
 join pitacco_private.food99_production_pilot g on g.store_id=p.store_id and g.enabled and g.actions_enabled and p.created_at>=g.cutover_at
 where p.store_id=s and p.source='99food' and a.provider_order_id=p_external and p.request_id=p_request
 and p.receipt->>'external_order_id'=p_external and p.receipt->>'environment'='production'
 and p.receipt->>'logistics' in ('loja','marketplace') and p.receipt->'is_test'='false'::jsonb
 and p.receipt->'test'='false'::jsonb and p.receipt->'provider_sandbox'='false'::jsonb
 and p.receipt->>'provider_app_id'='5764607618813790295'
 and p.receipt->>'provider_shop_id'='5764608224175853542'
 and p.receipt->>'provider_app_shop_id'=s::text for update of p;
 if not found then return 'not_admitted';end if;
 if o.status='accepted' and o.receipt->'provider_status'=to_jsonb(p_status) then return 'duplicate';end if;
 if o.status='pending' and o.preparation_status='preparing' and o.receipt->'provider_status'='100'::jsonb
 and p_status=200 then act:='confirm';
 elsif o.status='accepted' and o.preparation_status='preparing' and o.receipt->'provider_status'='200'::jsonb
 and o.receipt->>'logistics'='marketplace' and p_status in (400,500) then act:='ready';
 else return 'review_stage';end if;
 if exists(select 1 from public.deliveries d where d.order_id=o.id)
 or exists(select 1 from pitacco_private.food99_production_actions j where j.order_id=o.id
 and ((j.action=act and (j.state not in ('queued','review') or j.reserved_at is not null or j.acknowledged_at is not null))
 or (j.action<>act and j.state<>'committed' and not(j.action='confirm' and j.state='review' and j.reserved_at is null and j.acknowledged_at is null and o.receipt->'provider_external_accept_reconciled'='true'::jsonb))))
 then return 'review_journal';end if;
 if act='confirm' then
  update public.orders set status='accepted',accepted_at=coalesce(accepted_at,clock_timestamp()),
  receipt=receipt||jsonb_build_object('provider_status',200,'provider_accept_confirmed_at',clock_timestamp(),
  'provider_external_accept_reconciled',true,'provider_recovered_accepted',o.created_at>=clock_timestamp()-interval '10 minutes')
  where id=o.id;
 else
  update public.orders set preparation_status='ready',
  receipt=receipt||jsonb_build_object('provider_status',p_status,'provider_ready_confirmed_at',clock_timestamp(),'provider_external_ready_reconciled',true)
  where id=o.id;
 end if;
 update pitacco_private.food99_production_actions set state='review',provider_status=p_status
 where order_id=o.id and action=act and state='queued' and reserved_at is null;
 insert into public.operation_audit(store_id,order_id,action,details)
 values(s,o.id,'99food_external_stage_reconciled',jsonb_build_object('stage',act,'provider_status',p_status,'observed_epoch',p_observed,'provider_post_sent',false));
 return 'advance_'||act;
end $body$;
revoke all on function pitacco_private.food99_reconcile_external_stage(text,uuid,integer,bigint) from public,anon,authenticated,service_role;
-- A never-sent ready command with official evidence must not block cancellation.
do $patch$
declare f text;
 needle text:=$old$where a.order_id=o.id and a.state<>'committed'$old$;
 repl text:=$new$where a.order_id=o.id and a.state<>'committed'
 and not (a.action='ready' and a.state='review' and a.reserved_at is null
 and a.acknowledged_at is null and o.receipt->'provider_external_ready_reconciled'='true'::jsonb)$new$;
begin
 select pg_get_functiondef('pitacco_private.food99_production_enqueue(uuid,uuid,text,integer,text)'::regprocedure) into f;
 if strpos(f,repl)=0 then
  if strpos(f,needle)=0 then raise exception '99FOOD_ENQUEUE_STAGE_UNEXPECTED';end if;
  execute replace(f,needle,repl);
 end if;
end $patch$;
commit;
