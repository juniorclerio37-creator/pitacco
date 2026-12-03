-- Staging only, after staff-access-proposals.sql. Do not deploy until legacy endpoint audit
-- and restricted workspace routing are complete. No public.store_members row is granted.
begin;
create table if not exists pitacco_private.staff_access_bindings(
 proposal_id uuid primary key references pitacco_private.staff_access_proposals(id) on delete cascade,
 user_id uuid not null references auth.users(id) on delete cascade,
 proposal_revision bigint not null,
 bound_by uuid not null,
 bound_at timestamptz not null default now()
);
alter table pitacco_private.staff_access_bindings enable row level security;
revoke all on pitacco_private.staff_access_bindings from public,anon,authenticated;
create table if not exists pitacco_private.staff_binding_audit(
 id uuid primary key default gen_random_uuid(),
 proposal_id uuid not null references pitacco_private.staff_access_proposals(id) on delete cascade,
 store_id uuid not null references public.stores(id) on delete cascade,
 user_id uuid not null,
 actor_id uuid not null,
 action text not null check(action in ('bound','revoked')),
 created_at timestamptz not null default now()
);
alter table pitacco_private.staff_binding_audit enable row level security;
revoke all on pitacco_private.staff_binding_audit from public,anon,authenticated;

-- Only isolated employee accounts are eligible for this initial implementation.
-- Existing merchant/manager memberships and platform roles must not be repurposed.
create or replace function pitacco_private.staff_is_isolated(p_user uuid)
returns boolean language sql stable security definer set search_path='' as $isolation$
 select exists(select 1 from public.profiles p where p.id=p_user and p.role='lojista')
 and not exists(select 1 from public.store_members m where m.user_id=p_user)
 and not exists(select 1 from pitacco_private.store_member_invites i join auth.users u on lower(btrim(u.email))=i.email where u.id=p_user and i.claimed_at is null)
$isolation$;
revoke all on function pitacco_private.staff_is_isolated(uuid) from public,anon,authenticated;

create or replace function public.pitacco_bind_staff_kitchen(p_store uuid,p_proposal uuid,p_revision bigint)
returns void language plpgsql security definer set search_path='' as $bind$
declare actor uuid:=auth.uid(); profile_row pitacco_private.staff_access_proposals%rowtype; target uuid;
begin
 if actor is null or not public.is_store_manager(p_store) then raise exception 'Sem permissão' using errcode='42501';end if;
 select * into profile_row from pitacco_private.staff_access_proposals
 where id=p_proposal and store_id=p_store and revision=p_revision and status='pending' for update;
 if not found then raise exception 'Perfil indisponível ou alterado' using errcode='40001';end if;
 -- Fail closed until each additional capability has a verified server implementation.
 if not ('orders.view'=any(profile_row.permissions)) or not (profile_row.permissions<@array['orders.view','orders.prepare']::text[]) then
  raise exception 'Este conjunto de permissões ainda não está disponível para ativação' using errcode='22023';
 end if;
 select u.id into target from auth.users u where lower(btrim(u.email))=profile_row.email
 and u.email_confirmed_at is not null and (u.banned_until is null or u.banned_until<=now());
 if target is null or target=actor or not pitacco_private.staff_is_isolated(target) then
  raise exception 'É necessária uma conta individual com e-mail confirmado, sem vínculo administrativo';
 end if;
 insert into pitacco_private.staff_access_bindings(proposal_id,user_id,proposal_revision,bound_by)
 values(profile_row.id,target,profile_row.revision,actor)
 on conflict(proposal_id) do update set user_id=excluded.user_id,proposal_revision=excluded.proposal_revision,bound_by=excluded.bound_by,bound_at=now();
 insert into pitacco_private.staff_binding_audit(proposal_id,store_id,user_id,actor_id,action)
 values(profile_row.id,p_store,target,actor,'bound');
end $bind$;

create or replace function public.pitacco_revoke_staff_kitchen(p_store uuid,p_proposal uuid,p_revision bigint)
returns void language plpgsql security definer set search_path='' as $revoke$
declare actor uuid:=auth.uid(); target uuid;
begin
 if actor is null or not public.is_store_manager(p_store) then raise exception 'Sem permissão' using errcode='42501';end if;
 perform 1 from pitacco_private.staff_access_proposals where id=p_proposal and store_id=p_store and revision=p_revision for update;
 if not found then raise exception 'Perfil indisponível ou alterado' using errcode='40001';end if;
 delete from pitacco_private.staff_access_bindings where proposal_id=p_proposal returning user_id into target;
 if target is not null then
  insert into pitacco_private.staff_binding_audit(proposal_id,store_id,user_id,actor_id,action) values(p_proposal,p_store,target,actor,'revoked');
 end if;
end $revoke$;

-- Verify the live authentication session, confirmed email, proposal revision and exact capability.
-- Never infer staff authority from user_metadata or a legacy store membership.
create or replace function pitacco_private.staff_has_capability(p_store uuid,p_capability text)
returns boolean language sql stable security definer set search_path='' as $allowed$
 select auth.uid() is not null and p_capability in ('orders.view','orders.prepare')
 and pitacco_private.staff_is_isolated(auth.uid())
 and exists(
 select 1 from pitacco_private.staff_access_bindings b
 join pitacco_private.staff_access_proposals p on p.id=b.proposal_id and p.revision=b.proposal_revision
 join auth.users u on u.id=b.user_id and lower(btrim(u.email))=p.email
 join auth.sessions s on s.user_id=u.id and s.id::text=auth.jwt()->>'session_id'
 where b.user_id=auth.uid() and p.store_id=p_store and p.status='pending'
 and p_capability=any(p.permissions) and u.email_confirmed_at is not null
 and (u.banned_until is null or u.banned_until<=now()))
$allowed$;
revoke all on function pitacco_private.staff_has_capability(uuid,text) from public,anon,authenticated;

create or replace function public.pitacco_staff_workspaces()
returns jsonb language sql stable security definer set search_path='' as $workspaces$
 select coalesce(jsonb_agg(jsonb_build_object('store_id',p.store_id,'store_name',s.name,'permissions',p.permissions) order by s.name,p.store_id),'[]'::jsonb)
 from pitacco_private.staff_access_bindings b
 join pitacco_private.staff_access_proposals p on p.id=b.proposal_id and p.revision=b.proposal_revision
 join public.stores s on s.id=p.store_id
 where b.user_id=auth.uid() and pitacco_private.staff_has_capability(p.store_id,'orders.view')
$workspaces$;

-- Project preparation details, never the full receipt or modifier objects.
create or replace function pitacco_private.staff_kitchen_modifier(v jsonb,depth integer)
returns jsonb language plpgsql immutable set search_path='' as $modifier$
declare label_value text; children jsonb:='[]'::jsonb; qty text;
begin
 if depth>5 or v is null then return null;end if;
 if jsonb_typeof(v)='string' then return jsonb_build_object('name',left(v#>>'{}',240),'quantity','1','options',children);end if;
 if jsonb_typeof(v)<>'object' then return null;end if;
 label_value:=coalesce(case when jsonb_typeof(v->'name')='string' then v->>'name' end,
 case when jsonb_typeof(v->'title')='string' then v->>'title' end,
 case when jsonb_typeof(v->'label')='string' then v->>'label' end,
 case when jsonb_typeof(v#>'{option,name}')='string' then v#>>'{option,name}' end);
 if label_value is null then return null;end if;
 qty:=coalesce(v->>'quantity',v->>'qty','1');
 if depth<5 then
  select coalesce(jsonb_agg(m order by ord) filter(where m is not null),'[]'::jsonb) into children
  from (select ord,pitacco_private.staff_kitchen_modifier(value,depth+1) m
  from jsonb_array_elements(case when jsonb_typeof(v->'options')='array' then v->'options' else '[]'::jsonb end)
  with ordinality x(value,ord)) q;
 end if;
 return jsonb_build_object('name',left(label_value,240),'quantity',case when qty~'^[0-9]{1,6}([.,][0-9]{1,3})?
-- Item notes are preparation data but may include personal information typed by a customer. Order-level notes remain excluded.
create or replace function public.pitacco_staff_kitchen_orders(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $orders$
begin
 if not coalesce(pitacco_private.staff_has_capability(p_store,'orders.view'),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 return coalesce((
 select jsonb_agg(jsonb_build_object(
 'id',o.id,'number',left(coalesce(nullif(o.receipt->>'display_number',''),o.id::text),80),
 'source',o.source,'stage',o.preparation_status,'created_at',o.created_at,
 'scheduled_release_at',o.scheduled_release_at,
 'can_mark_ready',o.source='proprio' and o.preparation_status='preparing' and (o.scheduled_release_at is null or o.scheduled_release_at<=now())
 and not exists(select 1 from public.deliveries d where d.order_id=o.id and d.status in ('retirada','entregue','cancelada'))
 and pitacco_private.staff_has_capability(p_store,'orders.prepare'),
 'items',coalesce((select jsonb_agg(pitacco_private.staff_kitchen_item(i) order by ord)
 from jsonb_array_elements(case when jsonb_typeof(o.receipt->'items')='array' then o.receipt->'items' else '[]'::jsonb end) with ordinality x(i,ord)
 where jsonb_typeof(i)='object'),'[]'::jsonb)
 ) order by o.created_at,o.id)
 from (select id,receipt,source,preparation_status,created_at,scheduled_release_at from public.orders
 where store_id=p_store and status='accepted' and preparation_status in ('preparing','ready')
 and not exists(select 1 from public.deliveries d where d.order_id=orders.id and d.status in ('retirada','entregue','cancelada'))
 order by created_at,id limit 100) o
 ),'[]'::jsonb);
end $orders$;

-- Narrow preparation transition only; retain the original manager RPC unchanged.
-- iFood/partner actions, acceptance, cancellation, completion and printing remain denied.
create or replace function public.pitacco_staff_mark_own_ready(p_store uuid,p_order uuid)
returns void language plpgsql security definer set search_path='' as $ready$
declare target public.orders%rowtype; actor uuid:=auth.uid();
begin
 if actor is null then raise exception 'Sem permissão' using errcode='42501';end if;
 -- Serialize with profile updates and revocation before reading authorization.
 perform 1 from pitacco_private.staff_access_proposals p join pitacco_private.staff_access_bindings b on b.proposal_id=p.id
 where p.store_id=p_store and b.user_id=actor for share of p,b;
 if not coalesce(pitacco_private.staff_has_capability(p_store,'orders.prepare'),false)
 or not coalesce(pitacco_private.staff_has_capability(p_store,'orders.view'),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 select * into target from public.orders where id=p_order and store_id=p_store for update;
 if not found then raise exception 'Pedido indisponível' using errcode='42501';end if;
 if target.status<>'accepted' or target.source<>'proprio' then raise exception 'Somente pedidos próprios aceitos podem avançar';end if;
 if target.preparation_status='ready' then return;end if;
 if target.preparation_status<>'preparing' or target.scheduled_release_at>now()
 or exists(select 1 from public.deliveries d where d.order_id=target.id and d.status in ('retirada','entregue','cancelada')) then
  raise exception 'Transição de preparo indisponível';
 end if;
 update public.orders set preparation_status='ready' where id=target.id and store_id=p_store;
 insert into public.operation_audit(store_id,order_id,actor,action,details)
 values(p_store,target.id,actor,'preparation_changed',jsonb_build_object('from',target.preparation_status,'to','ready','access','staff_kitchen'));
end $ready$;

revoke all on function public.pitacco_bind_staff_kitchen(uuid,uuid,bigint),public.pitacco_revoke_staff_kitchen(uuid,uuid,bigint),public.pitacco_staff_workspaces(),public.pitacco_staff_kitchen_orders(uuid),public.pitacco_staff_mark_own_ready(uuid,uuid) from public,anon,authenticated;
grant execute on function public.pitacco_bind_staff_kitchen(uuid,uuid,bigint),public.pitacco_revoke_staff_kitchen(uuid,uuid,bigint),public.pitacco_staff_workspaces(),public.pitacco_staff_kitchen_orders(uuid),public.pitacco_staff_mark_own_ready(uuid,uuid) to authenticated;
notify pgrst,'reload schema';
commit;
 then qty else '1' end,
 'group',case when v->>'group' in ('Sabor','Tamanho','Borda','Massa','Adicional') then v->>'group' end,
 'fraction',case when v->>'group'='Sabor' and coalesce(v->>'numerator','')~'^[1-9][0-9]?
-- Free-text notes and nested modifiers are intentionally omitted in this initial staging endpoint.
create or replace function public.pitacco_staff_kitchen_orders(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $orders$
begin
 if not coalesce(pitacco_private.staff_has_capability(p_store,'orders.view'),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 return coalesce((
 select jsonb_agg(jsonb_build_object(
 'id',o.id,'number',left(coalesce(nullif(o.receipt->>'display_number',''),o.id::text),80),
 'source',o.source,'stage',o.preparation_status,'created_at',o.created_at,
 'scheduled_release_at',o.scheduled_release_at,
 'can_mark_ready',o.source='proprio' and o.preparation_status='preparing' and (o.scheduled_release_at is null or o.scheduled_release_at<=now())
 and not exists(select 1 from public.deliveries d where d.order_id=o.id and d.status in ('retirada','entregue','cancelada'))
 and pitacco_private.staff_has_capability(p_store,'orders.prepare'),
 'items',coalesce((select jsonb_agg(pitacco_private.staff_kitchen_item(i) order by ord)
 from jsonb_array_elements(case when jsonb_typeof(o.receipt->'items')='array' then o.receipt->'items' else '[]'::jsonb end) with ordinality x(i,ord)
 where jsonb_typeof(i)='object'),'[]'::jsonb)
 ) order by o.created_at,o.id)
 from (select id,receipt,source,preparation_status,created_at,scheduled_release_at from public.orders
 where store_id=p_store and status='accepted' and preparation_status in ('preparing','ready')
 and not exists(select 1 from public.deliveries d where d.order_id=orders.id and d.status in ('retirada','entregue','cancelada'))
 order by created_at,id limit 100) o
 ),'[]'::jsonb);
end $orders$;

-- Narrow preparation transition only; retain the original manager RPC unchanged.
-- iFood/partner actions, acceptance, cancellation, completion and printing remain denied.
create or replace function public.pitacco_staff_mark_own_ready(p_store uuid,p_order uuid)
returns void language plpgsql security definer set search_path='' as $ready$
declare target public.orders%rowtype; actor uuid:=auth.uid();
begin
 if actor is null then raise exception 'Sem permissão' using errcode='42501';end if;
 -- Serialize with profile updates and revocation before reading authorization.
 perform 1 from pitacco_private.staff_access_proposals p join pitacco_private.staff_access_bindings b on b.proposal_id=p.id
 where p.store_id=p_store and b.user_id=actor for share of p,b;
 if not coalesce(pitacco_private.staff_has_capability(p_store,'orders.prepare'),false)
 or not coalesce(pitacco_private.staff_has_capability(p_store,'orders.view'),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 select * into target from public.orders where id=p_order and store_id=p_store for update;
 if not found then raise exception 'Pedido indisponível' using errcode='42501';end if;
 if target.status<>'accepted' or target.source<>'proprio' then raise exception 'Somente pedidos próprios aceitos podem avançar';end if;
 if target.preparation_status='ready' then return;end if;
 if target.preparation_status<>'preparing' or target.scheduled_release_at>now()
 or exists(select 1 from public.deliveries d where d.order_id=target.id and d.status in ('retirada','entregue','cancelada')) then
  raise exception 'Transição de preparo indisponível';
 end if;
 update public.orders set preparation_status='ready' where id=target.id and store_id=p_store;
 insert into public.operation_audit(store_id,order_id,actor,action,details)
 values(p_store,target.id,actor,'preparation_changed',jsonb_build_object('from',target.preparation_status,'to','ready','access','staff_kitchen'));
end $ready$;

revoke all on function public.pitacco_bind_staff_kitchen(uuid,uuid,bigint),public.pitacco_revoke_staff_kitchen(uuid,uuid,bigint),public.pitacco_staff_workspaces(),public.pitacco_staff_kitchen_orders(uuid),public.pitacco_staff_mark_own_ready(uuid,uuid) from public,anon,authenticated;
grant execute on function public.pitacco_bind_staff_kitchen(uuid,uuid,bigint),public.pitacco_revoke_staff_kitchen(uuid,uuid,bigint),public.pitacco_staff_workspaces(),public.pitacco_staff_kitchen_orders(uuid),public.pitacco_staff_mark_own_ready(uuid,uuid) to authenticated;
notify pgrst,'reload schema';
commit;
 and coalesce(v->>'denominator','')~'^[1-9][0-9]?
-- Free-text notes and nested modifiers are intentionally omitted in this initial staging endpoint.
create or replace function public.pitacco_staff_kitchen_orders(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $orders$
begin
 if not coalesce(pitacco_private.staff_has_capability(p_store,'orders.view'),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 return coalesce((
 select jsonb_agg(jsonb_build_object(
 'id',o.id,'number',left(coalesce(nullif(o.receipt->>'display_number',''),o.id::text),80),
 'source',o.source,'stage',o.preparation_status,'created_at',o.created_at,
 'scheduled_release_at',o.scheduled_release_at,
 'can_mark_ready',o.source='proprio' and o.preparation_status='preparing' and (o.scheduled_release_at is null or o.scheduled_release_at<=now())
 and not exists(select 1 from public.deliveries d where d.order_id=o.id and d.status in ('retirada','entregue','cancelada'))
 and pitacco_private.staff_has_capability(p_store,'orders.prepare'),
 'items',coalesce((select jsonb_agg(pitacco_private.staff_kitchen_item(i) order by ord)
 from jsonb_array_elements(case when jsonb_typeof(o.receipt->'items')='array' then o.receipt->'items' else '[]'::jsonb end) with ordinality x(i,ord)
 where jsonb_typeof(i)='object'),'[]'::jsonb)
 ) order by o.created_at,o.id)
 from (select id,receipt,source,preparation_status,created_at,scheduled_release_at from public.orders
 where store_id=p_store and status='accepted' and preparation_status in ('preparing','ready')
 and not exists(select 1 from public.deliveries d where d.order_id=orders.id and d.status in ('retirada','entregue','cancelada'))
 order by created_at,id limit 100) o
 ),'[]'::jsonb);
end $orders$;

-- Narrow preparation transition only; retain the original manager RPC unchanged.
-- iFood/partner actions, acceptance, cancellation, completion and printing remain denied.
create or replace function public.pitacco_staff_mark_own_ready(p_store uuid,p_order uuid)
returns void language plpgsql security definer set search_path='' as $ready$
declare target public.orders%rowtype; actor uuid:=auth.uid();
begin
 if actor is null then raise exception 'Sem permissão' using errcode='42501';end if;
 -- Serialize with profile updates and revocation before reading authorization.
 perform 1 from pitacco_private.staff_access_proposals p join pitacco_private.staff_access_bindings b on b.proposal_id=p.id
 where p.store_id=p_store and b.user_id=actor for share of p,b;
 if not coalesce(pitacco_private.staff_has_capability(p_store,'orders.prepare'),false)
 or not coalesce(pitacco_private.staff_has_capability(p_store,'orders.view'),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 select * into target from public.orders where id=p_order and store_id=p_store for update;
 if not found then raise exception 'Pedido indisponível' using errcode='42501';end if;
 if target.status<>'accepted' or target.source<>'proprio' then raise exception 'Somente pedidos próprios aceitos podem avançar';end if;
 if target.preparation_status='ready' then return;end if;
 if target.preparation_status<>'preparing' or target.scheduled_release_at>now()
 or exists(select 1 from public.deliveries d where d.order_id=target.id and d.status in ('retirada','entregue','cancelada')) then
  raise exception 'Transição de preparo indisponível';
 end if;
 update public.orders set preparation_status='ready' where id=target.id and store_id=p_store;
 insert into public.operation_audit(store_id,order_id,actor,action,details)
 values(p_store,target.id,actor,'preparation_changed',jsonb_build_object('from',target.preparation_status,'to','ready','access','staff_kitchen'));
end $ready$;

revoke all on function public.pitacco_bind_staff_kitchen(uuid,uuid,bigint),public.pitacco_revoke_staff_kitchen(uuid,uuid,bigint),public.pitacco_staff_workspaces(),public.pitacco_staff_kitchen_orders(uuid),public.pitacco_staff_mark_own_ready(uuid,uuid) from public,anon,authenticated;
grant execute on function public.pitacco_bind_staff_kitchen(uuid,uuid,bigint),public.pitacco_revoke_staff_kitchen(uuid,uuid,bigint),public.pitacco_staff_workspaces(),public.pitacco_staff_kitchen_orders(uuid),public.pitacco_staff_mark_own_ready(uuid,uuid) to authenticated;
notify pgrst,'reload schema';
commit;
 then (v->>'numerator')||'/'||(v->>'denominator') end,
 'options',children);
end $modifier$;
revoke all on function pitacco_private.staff_kitchen_modifier(jsonb,integer) from public,anon,authenticated;

create or replace function pitacco_private.staff_kitchen_item(v jsonb)
returns jsonb language plpgsql immutable set search_path='' as $item$
declare opts jsonb:='[]'::jsonb; k text; projected jsonb; qty text;
begin
 foreach k in array array['options','complements','additions','modifiers'] loop
  select coalesce(jsonb_agg(m order by ord) filter(where m is not null),'[]'::jsonb) into projected
  from (select ord,pitacco_private.staff_kitchen_modifier(value,0) m
  from jsonb_array_elements(case when jsonb_typeof(v->k)='array' then v->k else '[]'::jsonb end)
  with ordinality x(value,ord)) q;
  opts:=opts||projected;
 end loop;
 qty:=coalesce(v->>'quantity',v->>'qty','1');
 return jsonb_build_object('name',left(coalesce(case when jsonb_typeof(v->'name')='string' then v->>'name' end,case when jsonb_typeof(v->'title')='string' then v->>'title' end,'Produto'),240),
 'quantity',case when qty~'^[0-9]{1,6}([.,][0-9]{1,3})?
-- Free-text notes and nested modifiers are intentionally omitted in this initial staging endpoint.
create or replace function public.pitacco_staff_kitchen_orders(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $orders$
begin
 if not coalesce(pitacco_private.staff_has_capability(p_store,'orders.view'),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 return coalesce((
 select jsonb_agg(jsonb_build_object(
 'id',o.id,'number',left(coalesce(nullif(o.receipt->>'display_number',''),o.id::text),80),
 'source',o.source,'stage',o.preparation_status,'created_at',o.created_at,
 'scheduled_release_at',o.scheduled_release_at,
 'can_mark_ready',o.source='proprio' and o.preparation_status='preparing' and (o.scheduled_release_at is null or o.scheduled_release_at<=now())
 and not exists(select 1 from public.deliveries d where d.order_id=o.id and d.status in ('retirada','entregue','cancelada'))
 and pitacco_private.staff_has_capability(p_store,'orders.prepare'),
 'items',coalesce((select jsonb_agg(pitacco_private.staff_kitchen_item(i) order by ord)
 from jsonb_array_elements(case when jsonb_typeof(o.receipt->'items')='array' then o.receipt->'items' else '[]'::jsonb end) with ordinality x(i,ord)
 where jsonb_typeof(i)='object'),'[]'::jsonb)
 ) order by o.created_at,o.id)
 from (select id,receipt,source,preparation_status,created_at,scheduled_release_at from public.orders
 where store_id=p_store and status='accepted' and preparation_status in ('preparing','ready')
 and not exists(select 1 from public.deliveries d where d.order_id=orders.id and d.status in ('retirada','entregue','cancelada'))
 order by created_at,id limit 100) o
 ),'[]'::jsonb);
end $orders$;

-- Narrow preparation transition only; retain the original manager RPC unchanged.
-- iFood/partner actions, acceptance, cancellation, completion and printing remain denied.
create or replace function public.pitacco_staff_mark_own_ready(p_store uuid,p_order uuid)
returns void language plpgsql security definer set search_path='' as $ready$
declare target public.orders%rowtype; actor uuid:=auth.uid();
begin
 if actor is null then raise exception 'Sem permissão' using errcode='42501';end if;
 -- Serialize with profile updates and revocation before reading authorization.
 perform 1 from pitacco_private.staff_access_proposals p join pitacco_private.staff_access_bindings b on b.proposal_id=p.id
 where p.store_id=p_store and b.user_id=actor for share of p,b;
 if not coalesce(pitacco_private.staff_has_capability(p_store,'orders.prepare'),false)
 or not coalesce(pitacco_private.staff_has_capability(p_store,'orders.view'),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 select * into target from public.orders where id=p_order and store_id=p_store for update;
 if not found then raise exception 'Pedido indisponível' using errcode='42501';end if;
 if target.status<>'accepted' or target.source<>'proprio' then raise exception 'Somente pedidos próprios aceitos podem avançar';end if;
 if target.preparation_status='ready' then return;end if;
 if target.preparation_status<>'preparing' or target.scheduled_release_at>now()
 or exists(select 1 from public.deliveries d where d.order_id=target.id and d.status in ('retirada','entregue','cancelada')) then
  raise exception 'Transição de preparo indisponível';
 end if;
 update public.orders set preparation_status='ready' where id=target.id and store_id=p_store;
 insert into public.operation_audit(store_id,order_id,actor,action,details)
 values(p_store,target.id,actor,'preparation_changed',jsonb_build_object('from',target.preparation_status,'to','ready','access','staff_kitchen'));
end $ready$;

revoke all on function public.pitacco_bind_staff_kitchen(uuid,uuid,bigint),public.pitacco_revoke_staff_kitchen(uuid,uuid,bigint),public.pitacco_staff_workspaces(),public.pitacco_staff_kitchen_orders(uuid),public.pitacco_staff_mark_own_ready(uuid,uuid) from public,anon,authenticated;
grant execute on function public.pitacco_bind_staff_kitchen(uuid,uuid,bigint),public.pitacco_revoke_staff_kitchen(uuid,uuid,bigint),public.pitacco_staff_workspaces(),public.pitacco_staff_kitchen_orders(uuid),public.pitacco_staff_mark_own_ready(uuid,uuid) to authenticated;
notify pgrst,'reload schema';
commit;
 then qty else '1' end,
 'notes',case when jsonb_typeof(v->'notes')='string' then left(v->>'notes',1000) end,'options',opts);
end $item$;
revoke all on function pitacco_private.staff_kitchen_item(jsonb) from public,anon,authenticated;

-- Return an explicit allowlist, never the raw orders row or receipt.
-- Free-text notes and nested modifiers are intentionally omitted in this initial staging endpoint.
create or replace function public.pitacco_staff_kitchen_orders(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $orders$
begin
 if not coalesce(pitacco_private.staff_has_capability(p_store,'orders.view'),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 return coalesce((
 select jsonb_agg(jsonb_build_object(
 'id',o.id,'number',left(coalesce(nullif(o.receipt->>'display_number',''),o.id::text),80),
 'source',o.source,'stage',o.preparation_status,'created_at',o.created_at,
 'scheduled_release_at',o.scheduled_release_at,
 'can_mark_ready',o.source='proprio' and o.preparation_status='preparing' and (o.scheduled_release_at is null or o.scheduled_release_at<=now())
 and not exists(select 1 from public.deliveries d where d.order_id=o.id and d.status in ('retirada','entregue','cancelada'))
 and pitacco_private.staff_has_capability(p_store,'orders.prepare'),
 'items',coalesce((select jsonb_agg(pitacco_private.staff_kitchen_item(i) order by ord)
 from jsonb_array_elements(case when jsonb_typeof(o.receipt->'items')='array' then o.receipt->'items' else '[]'::jsonb end) with ordinality x(i,ord)
 where jsonb_typeof(i)='object'),'[]'::jsonb)
 ) order by o.created_at,o.id)
 from (select id,receipt,source,preparation_status,created_at,scheduled_release_at from public.orders
 where store_id=p_store and status='accepted' and preparation_status in ('preparing','ready')
 and not exists(select 1 from public.deliveries d where d.order_id=orders.id and d.status in ('retirada','entregue','cancelada'))
 order by created_at,id limit 100) o
 ),'[]'::jsonb);
end $orders$;

-- Narrow preparation transition only; retain the original manager RPC unchanged.
-- iFood/partner actions, acceptance, cancellation, completion and printing remain denied.
create or replace function public.pitacco_staff_mark_own_ready(p_store uuid,p_order uuid)
returns void language plpgsql security definer set search_path='' as $ready$
declare target public.orders%rowtype; actor uuid:=auth.uid();
begin
 if actor is null then raise exception 'Sem permissão' using errcode='42501';end if;
 -- Serialize with profile updates and revocation before reading authorization.
 perform 1 from pitacco_private.staff_access_proposals p join pitacco_private.staff_access_bindings b on b.proposal_id=p.id
 where p.store_id=p_store and b.user_id=actor for share of p,b;
 if not coalesce(pitacco_private.staff_has_capability(p_store,'orders.prepare'),false)
 or not coalesce(pitacco_private.staff_has_capability(p_store,'orders.view'),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 select * into target from public.orders where id=p_order and store_id=p_store for update;
 if not found then raise exception 'Pedido indisponível' using errcode='42501';end if;
 if target.status<>'accepted' or target.source<>'proprio' then raise exception 'Somente pedidos próprios aceitos podem avançar';end if;
 if target.preparation_status='ready' then return;end if;
 if target.preparation_status<>'preparing' or target.scheduled_release_at>now()
 or exists(select 1 from public.deliveries d where d.order_id=target.id and d.status in ('retirada','entregue','cancelada')) then
  raise exception 'Transição de preparo indisponível';
 end if;
 update public.orders set preparation_status='ready' where id=target.id and store_id=p_store;
 insert into public.operation_audit(store_id,order_id,actor,action,details)
 values(p_store,target.id,actor,'preparation_changed',jsonb_build_object('from',target.preparation_status,'to','ready','access','staff_kitchen'));
end $ready$;

revoke all on function public.pitacco_bind_staff_kitchen(uuid,uuid,bigint),public.pitacco_revoke_staff_kitchen(uuid,uuid,bigint),public.pitacco_staff_workspaces(),public.pitacco_staff_kitchen_orders(uuid),public.pitacco_staff_mark_own_ready(uuid,uuid) from public,anon,authenticated;
grant execute on function public.pitacco_bind_staff_kitchen(uuid,uuid,bigint),public.pitacco_revoke_staff_kitchen(uuid,uuid,bigint),public.pitacco_staff_workspaces(),public.pitacco_staff_kitchen_orders(uuid),public.pitacco_staff_mark_own_ready(uuid,uuid) to authenticated;
notify pgrst,'reload schema';
commit;
