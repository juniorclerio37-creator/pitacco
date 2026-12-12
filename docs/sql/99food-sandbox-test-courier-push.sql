-- Restore assignment alerts ONLY for the existing, expressly authorized
-- 99Food sandbox courier and sandbox-marked own-delivery orders.
-- Keep the home-store restriction for every other source and courier.
begin;
set local lock_timeout='3s';
create or replace function pitacco_private.food99_test_courier_push_allowed(
 p_courier uuid,p_store uuid,p_order uuid
) returns boolean language sql stable security invoker set search_path='' as $allowed$
 select coalesce(
 p_store='1481c0c6-5b87-4737-9d1a-96ae5c1615d9'::uuid
 and p_courier='d2c2d04a-8545-449f-94f3-b67f5237d6c3'::uuid
 and public.pitacco_courier_test_access(p_courier,p_store)
 and exists(select 1 from public.couriers c where c.id=p_courier and c.active and c.available and c.fleet_type='propria')
 and exists(select 1 from public.orders o join pitacco_private.food99_courier_pilots g
 on g.store_id=o.store_id and g.enabled and o.created_at>=g.cutover_at
 where o.id=p_order and o.store_id=p_store and o.source='99food'
 and o.receipt->'provider_sandbox'='true'::jsonb and o.receipt->'is_test'='true'::jsonb
 and o.receipt->'test'='true'::jsonb and o.receipt->>'environment'='sandbox'
 and o.receipt->>'logistics'='loja'),false)
$allowed$;
revoke all on function pitacco_private.food99_test_courier_push_allowed(uuid,uuid,uuid) from public,anon,authenticated,service_role;
do $patch$
declare x record; d text; f regprocedure;
begin
 for x in select * from (values
 ('pitacco_private.enqueue_courier_push()',
  'c.store_id=new.store_id',
  '(c.store_id=new.store_id or pitacco_private.food99_test_courier_push_allowed(c.id,new.store_id,new.order_id))'),
 ('public.pitacco_claim_courier_push()',
  'c.store_id=d.store_id',
  '(c.store_id=d.store_id or pitacco_private.food99_test_courier_push_allowed(c.id,d.store_id,d.order_id))')
 ) as v(sig,anchor,replacement)
 loop
  f:=to_regprocedure(x.sig);
  if f is null then raise exception 'COURIER_PUSH_FUNCTION_MISSING';end if;
  d:=pg_get_functiondef(f);
  if strpos(d,x.replacement)>0 then continue;end if;
  if length(d)-length(replace(d,x.anchor,''))<>length(x.anchor)
  or strpos(d,'pitacco_courier_test_access')>0
  or strpos(d,'food99_test_courier_push_allowed')>0
  then raise exception 'COURIER_PUSH_FUNCTION_UNKNOWN_REVISION';end if;
  execute replace(d,x.anchor,x.replacement);
 end loop;
end $patch$;
commit;
