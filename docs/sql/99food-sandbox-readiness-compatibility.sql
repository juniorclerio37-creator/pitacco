-- Apply only after local-readiness and departure-intents, as part of the
-- disabled new pilot. Existing ready/400 orders retain their original path.
begin;
create or replace function pitacco_private.food99_has_local_ready(p_store uuid,p_order uuid)
returns boolean language sql stable security invoker set search_path='' as $proof$
 select exists(
 select 1 from public.orders o
 join pitacco_private.food99_local_ready_proofs p on p.order_id=o.id and p.store_id=o.store_id and p.provider_order_id=o.receipt->>'external_order_id'
 join pitacco_private.food99_preparation_requests q on q.id=p.request_id and q.order_id=o.id and q.store_id=o.store_id and q.actor_id=p.actor_id and q.action='ready' and q.state='confirmed'
 join pitacco_private.food99_action_journal j on j.order_id=o.id and j.store_id=o.store_id and j.request_id=o.request_id and j.provider_order_id=p.provider_order_id and j.action='confirm' and j.state='committed' and j.provider_status=200
 join pitacco_private.food99_action_journal ready_j on ready_j.id=p.journal_id and ready_j.order_id=o.id and ready_j.store_id=o.store_id and ready_j.request_id=o.request_id and ready_j.provider_order_id=p.provider_order_id and ready_j.actor_id=p.actor_id and ready_j.action='ready' and ready_j.state='committed' and ready_j.provider_status=200 and ready_j.provider_errno=0
 where o.id=p_order and o.store_id=p_store and o.source='99food' and o.status='accepted' and o.preparation_status='ready'
 and o.receipt->'provider_status'='200'::jsonb and o.receipt->'provider_ready_at_status_200'='true'::jsonb
 and o.receipt->'provider_sandbox'='true'::jsonb and o.receipt->'is_test'='true'::jsonb
 and o.receipt->'test'='true'::jsonb and o.receipt->>'environment'='sandbox' and o.receipt->>'logistics'='loja'
 );
$proof$;
revoke all on function pitacco_private.food99_has_local_ready(uuid,uuid) from public,anon,authenticated,service_role;

-- Preserve all existing assignment checks including real GPS/ETA and the
-- exact manual permit. Only extend the readiness proof alternative.
do $patch$
declare f text; a text; n text;
begin
 f:=pg_get_functiondef('pitacco_private.food99_guard_dispatch()'::regprocedure);
 a:=$a$then raise exception '99Food exige preparo oficial antes do despacho'$a$;
 if strpos(f,'food99_manual_dispatch_permits')=0 or strpos(f,'j.provider_status in (400,500)')=0
 or length(f)-length(replace(f,a,''))<>length(a) then raise exception '99FOOD_ASSIGNMENT_REVISION_MISMATCH';end if;
 n:=$n$and not (
  pitacco_private.food99_has_local_ready(new.store_id,new.order_id)
  and exists(select 1 from pitacco_private.food99_departure_pilots p join public.orders o on o.store_id=p.store_id and o.created_at>=p.cutover_at
    join pitacco_private.food99_dispatch_pilots g on g.store_id=o.store_id and g.enabled and o.created_at>=g.cutover_at
    where o.id=new.order_id and p.store_id=new.store_id and p.enabled)
  and not exists(select 1 from pitacco_private.food99_preparation_requests q where q.order_id=new.order_id and q.store_id=new.store_id and q.action='cancel' and q.state in ('queued','claimed','review'))
 ) then raise exception '99Food exige preparo oficial antes do despacho'$n$;
 execute replace(f,a,n);

 -- Cancellation remains available while prepared locally but still 200
 -- externally. Never trust the receipt flag alone: require exact proof.
 f:=pg_get_functiondef('public.pitacco_99food_request_cancel(uuid,integer,text)'::regprocedure);
 a:=$a$or (o.status='accepted' and o.preparation_status='preparing' and o.receipt->'provider_status'='200'::jsonb)$a$;
 if length(f)-length(replace(f,a,''))<>length(a) or strpos(f,'food99_cancel_reason_catalog')=0 then raise exception '99FOOD_CANCEL_REQUEST_REVISION_MISMATCH';end if;
 execute replace(f,a,a||' or pitacco_private.food99_has_local_ready(o.store_id,o.id)');
 f:=pg_get_functiondef('pitacco_private.food99_reserve_action(uuid,uuid,uuid,text,uuid,text,integer)'::regprocedure);
 a:=$a$or (p_expected=200 and o.status='accepted' and o.preparation_status='preparing')$a$;
 if length(f)-length(replace(f,a,''))<>length(a) or strpos(f,'p_action=''cancel''')=0 then raise exception '99FOOD_CANCEL_RESERVE_REVISION_MISMATCH';end if;
 execute replace(f,a,a||' or (p_expected=200 and pitacco_private.food99_has_local_ready(o.store_id,o.id))');
end $patch$;
-- The future dispatch reservation must share the same journal and locks;
-- do not enable this pilot until then.
commit;
