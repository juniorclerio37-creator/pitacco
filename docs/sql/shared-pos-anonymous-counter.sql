-- Shared anonymous counter sale, staging. Reuse the existing payment/order
-- transaction instead of building a second owner checkout.
begin;
create or replace function pitacco_private.pos_can_create(p_store uuid)
returns boolean language sql stable security definer set search_path='' as $pos$
 select coalesce(auth.uid() is not null and (public.is_store_manager(p_store) or pitacco_private.staff_has_capability(p_store,'orders.create')),false);
$pos$;
revoke all on function pitacco_private.pos_can_create(uuid) from public,anon,authenticated,service_role;
do $shared$
declare f regprocedure; d text; n text;
begin
 foreach f in array array[
 'pitacco_private.staff_counter_method_allowed(uuid,uuid,text,text[],text[])'::regprocedure,
 'public.pitacco_staff_counter_payment_options(uuid)'::regprocedure,
 'pitacco_private.staff_counter_payment_price(uuid,uuid,text,numeric,numeric,numeric)'::regprocedure,
 'pitacco_private.staff_counter_external_checkout(text,uuid,text,text,text,jsonb,text,text,text)'::regprocedure,
 'pitacco_private.staff_counter_external_receipt(uuid,uuid,numeric,text,uuid)'::regprocedure,
 'public.pitacco_staff_create_anonymous_counter(uuid,uuid,jsonb,text,text,bigint,bigint)'::regprocedure
 ] loop
  d:=pg_get_functiondef(f);
  n:=replace(replace(d,$a$pitacco_private.staff_has_capability(p_store,'orders.create')$a$,'pitacco_private.pos_can_create(p_store)'),$a$pitacco_private.staff_has_capability(m.store_id,'orders.create')$a$,'pitacco_private.pos_can_create(m.store_id)');
  if n=d then raise exception 'Unexpected shared checkout authorization: %',f;end if;
  execute n;
 end loop;
 -- Canonical checkout already validates availability, pizza/combos, options,
 -- prices and stock. Preserve the outer request fingerprint and identity guard.
 d:=pg_get_functiondef('public.pitacco_staff_create_anonymous_counter(uuid,uuid,jsonb,text,text,bigint,bigint)'::regprocedure);
 n:=replace(d,$a$
  and not exists(select 1 from pitacco_private.pizza_catalog pc where pc.product_id=p.id)
  and not exists(select 1 from pitacco_private.combo_catalog cc where cc.product_id=p.id))$a$,$a$)$a$);
 if n=d then raise exception 'Unexpected catalog restriction';end if;
 d:=n;
 n:=replace(d,$a$
  if exists(select 1 from jsonb_array_elements_text(entry->'options') v where not exists(
    select 1 from public.product_options o join public.product_option_groups g on g.id=o.group_id
    where o.id=v::uuid and o.store_id=p_store and g.store_id=p_store and g.product_id=pid and g.enabled and o.available))
  then raise exception 'Complemento indisponível' using errcode='42501';end if;$a$,'');
 if n=d then raise exception 'Unexpected duplicate complement validation';end if;
 execute n;
end $shared$;

create or replace function public.pitacco_pos_counter_payment_options(p_store uuid)
returns jsonb language sql stable security invoker set search_path='' as $pos$
 select public.pitacco_staff_counter_payment_options(p_store);
$pos$;
revoke all on function public.pitacco_pos_counter_payment_options(uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_pos_counter_payment_options(uuid) to authenticated;

create or replace function public.pitacco_pos_anonymous_counter(p_store uuid,p_request uuid,p_items jsonb,p_notes text,p_payment text,p_expected_cents bigint,p_price_revision bigint)
returns jsonb language plpgsql security definer set search_path='' as $pos$
declare oid uuid;
begin
 if not pitacco_private.pos_can_create(p_store) then raise exception 'Sem permissão' using errcode='42501';end if;
 oid:=public.pitacco_staff_create_anonymous_counter(p_store,p_request,p_items,p_notes,p_payment,p_expected_cents,p_price_revision);
 return jsonb_build_object('order_id',oid,'total',p_expected_cents::numeric/100,'payment_status','paid');
end $pos$;
revoke all on function public.pitacco_pos_anonymous_counter(uuid,uuid,jsonb,text,text,bigint,bigint) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_pos_anonymous_counter(uuid,uuid,jsonb,text,text,bigint,bigint) to authenticated;
notify pgrst,'reload schema';
commit;
