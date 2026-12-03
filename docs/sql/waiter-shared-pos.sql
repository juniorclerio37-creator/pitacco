-- Exclusive waiter capability and shared POS bootstrap, staging only.
begin;
create or replace function pitacco_private.staff_proposed_permission_ids()
returns text[] language sql immutable set search_path='' as $catalog$
 select array['orders.waiter','orders.view','orders.create','orders.accept','orders.prepare','orders.cancel','orders.history','orders.reprint','delivery.view','delivery.assign','delivery.manage','cash.manage']::text[]
$catalog$;

create or replace function pitacco_private.staff_operational_permissions_valid(p text[])
returns boolean language sql immutable set search_path='' as $valid$
 select coalesce(cardinality(p)>0 and cardinality(p)<=11 and array_position(p,null) is null
 and p<@pitacco_private.staff_proposed_permission_ids()
 and (not ('orders.waiter'=any(p)) or p=array['orders.waiter']::text[])
 and (not (p && array['orders.accept','orders.prepare','orders.cancel','orders.history','orders.reprint']::text[]) or 'orders.view'=any(p))
 and (not (p && array['delivery.assign','delivery.manage']::text[]) or 'delivery.view'=any(p)),false)
$valid$;
revoke all on function pitacco_private.staff_operational_permissions_valid(text[]) from public,anon,authenticated,service_role;

create or replace function pitacco_private.pos_can_create(p_store uuid)
returns boolean language sql stable security definer set search_path='' as $pos$
 select coalesce(auth.uid() is not null and (public.is_store_manager(p_store) or pitacco_private.staff_has_capability(p_store,'orders.create') or pitacco_private.staff_has_capability(p_store,'orders.waiter')),false);
$pos$;
revoke all on function pitacco_private.pos_can_create(uuid) from public,anon,authenticated,service_role;

-- Waiter may read only the published sales catalog and configured counter
-- payment choices. No general customer search, credit balance or store table.
create or replace function public.pitacco_waiter_pos_context(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $pos$
declare cfg public.public_menu_settings%rowtype; menu jsonb; methods jsonb;
begin
 if not coalesce(pitacco_private.staff_has_capability(p_store,'orders.waiter'),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 select * into cfg from public.public_menu_settings where store_id=p_store and enabled;
 if not found then raise exception 'Cardápio indisponível';end if;
 menu:=public.get_public_menu(cfg.slug);
 methods:=public.pitacco_pos_counter_payment_options(p_store);
 return jsonb_build_object('menu',jsonb_build_object('products',menu->'products','store',jsonb_build_object('slug',cfg.slug,'pickup_enabled',true,'delivery_enabled',false)),'methods',methods,
 'identified_cash',coalesce('dinheiro'=any(cfg.payment_methods),false) and exists(select 1 from jsonb_array_elements(methods) m where m->>'method'='dinheiro' and (m->>'revision')::bigint=0));
end $pos$;
revoke all on function public.pitacco_waiter_pos_context(uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_waiter_pos_context(uuid) to authenticated;

-- Only this fixed-mode counter path may use the legacy named cash writer.
-- The general pickup RPCs still require orders.create, never orders.waiter.
do $named$
declare f regprocedure; d text; n text;
begin
 foreach f in array array[
 'public.pitacco_staff_create_cash_counter(uuid,uuid,jsonb,text,text,text,boolean,bigint)'::regprocedure,
 'pitacco_private.staff_counter_cash_core(uuid,uuid,numeric,text,uuid)'::regprocedure
 ] loop
  d:=pg_get_functiondef(f);
  n:=replace(d,$a$pitacco_private.staff_has_capability(p_store,'orders.create')$a$,$a$(pitacco_private.staff_has_capability(p_store,'orders.create') or pitacco_private.staff_has_capability(p_store,'orders.waiter'))$a$);
  if n=d then raise exception 'Unexpected fixed counter gate: %',f;end if;
  if f='public.pitacco_staff_create_cash_counter(uuid,uuid,jsonb,text,text,text,boolean,bigint)'::regprocedure then
   n:=replace(n,' if p_no_customer is null or',$a$ if pitacco_private.staff_has_capability(p_store,'orders.waiter') and (p_no_customer is distinct from false or not coalesce((public.pitacco_waiter_pos_context(p_store)->>'identified_cash')::boolean,false)) then raise exception 'Forma de pagamento indisponível' using errcode='42501';end if;
 if p_no_customer is null or$a$);
   if strpos(n,'Forma de pagamento indisponível')=0 then raise exception 'Unexpected fixed counter payment gate';end if;
  end if;
  execute n;
 end loop;
 d:=pg_get_functiondef('pitacco_private.staff_checkout_core(uuid,uuid,text,text,text,text,jsonb,text,text,text,uuid,uuid)'::regprocedure);
 n:=replace(d,$a$pitacco_private.staff_has_capability(p_store,'orders.create')$a$,$a$(pitacco_private.staff_has_capability(p_store,'orders.create') or (p_sale_mode='balcao' and p_payment='dinheiro' and coalesce(p_coupon,'')='' and p_quote is null and p_fiado_customer is null and pitacco_private.staff_has_capability(p_store,'orders.waiter')))$a$);
 if n=d then raise exception 'Unexpected canonical gate';end if;
 execute n;
end $named$;
notify pgrst,'reload schema';
commit;
