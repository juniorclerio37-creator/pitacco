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

-- Permanent restricted identity marker. Revocation does not restore legacy routing.
create table if not exists pitacco_private.staff_restricted_identities(
 user_id uuid primary key references auth.users(id) on delete cascade,
 created_at timestamptz not null default now()
);
alter table pitacco_private.staff_restricted_identities enable row level security;
revoke all on pitacco_private.staff_restricted_identities from public,anon,authenticated;
insert into pitacco_private.staff_restricted_identities(user_id)
select user_id from pitacco_private.staff_access_bindings
union select a.user_id from pitacco_private.staff_binding_audit a join auth.users u on u.id=a.user_id
on conflict do nothing;


-- Staging: prevent the two identity models from ever being combined through
-- legacy membership writes, including self-service registration or invite claims.
-- Serialize both directions for the same identity, even when membership is absent.
create or replace function pitacco_private.staff_guard_legacy_membership()
returns trigger language plpgsql security definer set search_path='' as $staff_legacy_guard$
begin
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(new.user_id::text, 731026));
 if exists(select 1 from pitacco_private.staff_restricted_identities r where r.user_id=new.user_id) then
  raise exception 'Conta de funcionário não pode receber vínculo administrativo' using errcode='42501';
 end if;
 return new;
end $staff_legacy_guard$;
revoke all on function pitacco_private.staff_guard_legacy_membership() from public,anon,authenticated;
drop trigger if exists staff_guard_legacy_membership on public.store_members;
create trigger staff_guard_legacy_membership before insert or update on public.store_members
for each row execute function pitacco_private.staff_guard_legacy_membership();
-- Courier identity and platform owner membership are also privileged models.
-- All three use the same user-scoped transaction lock as the staff marker.
drop trigger if exists staff_guard_courier_identity on public.couriers;
create trigger staff_guard_courier_identity before insert or update of user_id on public.couriers
for each row execute function pitacco_private.staff_guard_legacy_membership();
drop trigger if exists staff_guard_platform_identity on pitacco_private.platform_owner;
create trigger staff_guard_platform_identity before insert or update of user_id on pitacco_private.platform_owner
for each row execute function pitacco_private.staff_guard_legacy_membership();

create or replace function pitacco_private.staff_guard_profile_role()
returns trigger language plpgsql security definer set search_path='' as $staff_profile_guard$
begin
 if new.role is distinct from 'lojista' then
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(new.id::text,731026));
  if exists(select 1 from pitacco_private.staff_restricted_identities r where r.user_id=new.id) then
   raise exception 'Conta de funcionário não pode receber outro papel' using errcode='42501';
  end if;
 end if;
 return new;
end $staff_profile_guard$;
revoke all on function pitacco_private.staff_guard_profile_role() from public,anon,authenticated,service_role;
drop trigger if exists staff_guard_profile_role on public.profiles;
create trigger staff_guard_profile_role before insert or update of role on public.profiles
for each row execute function pitacco_private.staff_guard_profile_role();

create or replace function pitacco_private.staff_guard_restricted_identity()
returns trigger language plpgsql security definer set search_path='' as $staff_identity_guard$
begin
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(new.user_id::text, 731026));
 if exists(select 1 from public.store_members m where m.user_id=new.user_id)
 or exists(select 1 from public.couriers c where c.user_id=new.user_id)
 or exists(select 1 from pitacco_private.platform_owner o where o.user_id=new.user_id)
 or not exists(select 1 from public.profiles p where p.id=new.user_id and p.role='lojista') then
  raise exception 'Conta administrativa não pode receber vínculo restrito' using errcode='42501';
 end if;
 return new;
end $staff_identity_guard$;
revoke all on function pitacco_private.staff_guard_restricted_identity() from public,anon,authenticated;
drop trigger if exists staff_guard_restricted_identity on pitacco_private.staff_restricted_identities;
create trigger staff_guard_restricted_identity before insert or update on pitacco_private.staff_restricted_identities
for each row execute function pitacco_private.staff_guard_restricted_identity();

-- Only isolated employee accounts are eligible for this initial implementation.
-- Existing merchant/manager memberships and platform roles must not be repurposed.
create or replace function pitacco_private.staff_is_isolated(p_user uuid)
returns boolean language sql stable security definer set search_path='' as $isolation$
 select exists(select 1 from public.profiles p where p.id=p_user and p.role='lojista')
 and not exists(select 1 from public.store_members m where m.user_id=p_user)
 and not exists(select 1 from public.couriers c where c.user_id=p_user)
 and not exists(select 1 from pitacco_private.platform_owner o where o.user_id=p_user)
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
 if not (profile_row.permissions && array['orders.view','delivery.view','catalog.view','inventory.view','customers.view','reports.view','cash.view','finance.view','couriers.manage','store.settings','loyalty.manage','integrations.manage','staff.manage']::text[]) or not (profile_row.permissions<@array['orders.view','orders.prepare','orders.history','orders.cancel','delivery.view','catalog.view','inventory.view','customers.view','reports.view','inventory.manage','cash.view','finance.view','orders.accept','orders.reprint','delivery.assign','delivery.manage','catalog.manage','finance.manage','cash.manage','couriers.manage','orders.create','store.settings','customers.manage','loyalty.manage','integrations.manage','staff.manage']::text[]) then
  raise exception 'Este conjunto de permissões ainda não está disponível para ativação' using errcode='22023';
 end if;
 select u.id into target from auth.users u where lower(btrim(u.email))=profile_row.email
 and u.email_confirmed_at is not null and (u.banned_until is null or u.banned_until<=now());
 if target is null or target=actor or not pitacco_private.staff_is_isolated(target) then
  raise exception 'É necessária uma conta individual com e-mail confirmado, sem vínculo administrativo';
 end if;
 insert into pitacco_private.staff_restricted_identities(user_id) values(target) on conflict do nothing;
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
 select auth.uid() is not null and p_capability in ('orders.view','orders.prepare','orders.history','orders.cancel','delivery.view','catalog.view','inventory.view','customers.view','reports.view','inventory.manage','cash.view','finance.view','orders.accept','orders.reprint','delivery.assign','delivery.manage','catalog.manage','finance.manage','cash.manage','couriers.manage','orders.create','store.settings','customers.manage','loyalty.manage','integrations.manage','staff.manage')
 and pitacco_private.staff_is_isolated(auth.uid())
 and exists(
 select 1 from pitacco_private.staff_access_bindings b
 join pitacco_private.staff_access_proposals p on p.id=b.proposal_id and p.revision=b.proposal_revision
 join auth.users u on u.id=b.user_id and lower(btrim(u.email))=p.email
 join auth.sessions s on s.user_id=u.id and s.id::text=auth.jwt()->>'session_id' and (s.not_after is null or s.not_after>now())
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
 where b.user_id=auth.uid() and (pitacco_private.staff_has_capability(p.store_id,'orders.view') or pitacco_private.staff_has_capability(p.store_id,'delivery.view') or pitacco_private.staff_has_capability(p.store_id,'catalog.view') or pitacco_private.staff_has_capability(p.store_id,'inventory.view') or pitacco_private.staff_has_capability(p.store_id,'customers.view') or pitacco_private.staff_has_capability(p.store_id,'reports.view') or pitacco_private.staff_has_capability(p.store_id,'cash.view') or pitacco_private.staff_has_capability(p.store_id,'finance.view') or pitacco_private.staff_has_capability(p.store_id,'couriers.manage') or pitacco_private.staff_has_capability(p.store_id,'store.settings') or pitacco_private.staff_has_capability(p.store_id,'loyalty.manage') or pitacco_private.staff_has_capability(p.store_id,'integrations.manage') or pitacco_private.staff_has_capability(p.store_id,'staff.manage'))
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
 return jsonb_build_object('name',left(label_value,240),'quantity',case when qty~'^[0-9]{1,6}([.,][0-9]{1,3})?$' then qty else '1' end,
 'group',case when v->>'group' in ('Sabor','Tamanho','Borda','Massa','Adicional') then v->>'group' end,
 'fraction',case when v->>'group'='Sabor' and coalesce(v->>'numerator','')~'^[1-9][0-9]?$' and coalesce(v->>'denominator','')~'^[1-9][0-9]?$' then (v->>'numerator')||'/'||(v->>'denominator') end,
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
 'quantity',case when qty~'^[0-9]{1,6}([.,][0-9]{1,3})?$' then qty else '1' end,
 'notes',case when jsonb_typeof(v->'notes')='string' then left(v->>'notes',1000) end,'options',opts);
end $item$;
revoke all on function pitacco_private.staff_kitchen_item(jsonb) from public,anon,authenticated;

-- Return an explicit allowlist, never the raw orders row or receipt.
-- Item notes may include customer-entered personal information; order-level notes remain excluded.
create or replace function public.pitacco_staff_kitchen_orders(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $orders$
begin
 if not coalesce(pitacco_private.staff_has_capability(p_store,'orders.view'),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 return coalesce((
 select jsonb_agg(jsonb_build_object(
 'id',o.id,'number',left(coalesce(nullif(o.receipt->>'display_number',''),o.id::text),80),
 'source',o.source,'stage',o.preparation_status,'created_at',o.created_at,
 'scheduled_release_at',o.scheduled_release_at,'status',o.status,
 'can_reprint',o.source='proprio' and o.status='accepted' and pitacco_private.staff_has_capability(p_store,'orders.reprint'),
 'can_accept',o.source='proprio' and o.status='pending' and o.receipt is not null and o.scheduled_for is null
 and lower(coalesce(o.receipt->>'payment',''))<>'fiado' and pitacco_private.staff_has_capability(p_store,'orders.accept'),
 'can_reject',o.source='proprio' and o.status='pending' and o.scheduled_for is null
 and lower(coalesce(o.receipt->>'payment',''))<>'fiado' and pitacco_private.staff_has_capability(p_store,'orders.accept')
 and not exists(select 1 from public.manual_payments m where m.order_id=o.id)
 and not exists(select 1 from public.store_payment_receipts r where r.order_id=o.id)
 and not exists(select 1 from public.deliveries d where d.order_id=o.id),
 'can_cancel',o.source='proprio' and o.status in ('pending','accepted')
 and pitacco_private.staff_has_capability(p_store,'orders.cancel')
 and not exists(select 1 from public.deliveries d where d.order_id=o.id and d.store_id=p_store and (d.status in ('retirada','entregue') or (d.logistics_provider='marketplace' and d.status<>'cancelada'))),
 'can_mark_ready',o.source='proprio' and o.status='accepted' and o.preparation_status='preparing' and (o.scheduled_release_at is null or o.scheduled_release_at<=now())
 and not exists(select 1 from public.deliveries d where d.order_id=o.id and d.status in ('retirada','entregue','cancelada'))
 and pitacco_private.staff_has_capability(p_store,'orders.prepare'),
 'items',coalesce((select jsonb_agg(pitacco_private.staff_kitchen_item(i) order by ord)
 from jsonb_array_elements(case when jsonb_typeof(o.receipt->'items')='array' then o.receipt->'items' else '[]'::jsonb end) with ordinality x(i,ord)
 where jsonb_typeof(i)='object'),'[]'::jsonb)
 ) order by o.created_at,o.id)
 from (select id,receipt,source,status,preparation_status,created_at,scheduled_release_at,scheduled_for from public.orders
 where store_id=p_store and preparation_status in ('preparing','ready')
 and (status='accepted' or (status='pending' and source='proprio' and (pitacco_private.staff_has_capability(p_store,'orders.cancel') or pitacco_private.staff_has_capability(p_store,'orders.accept'))))
 and not exists(select 1 from public.deliveries d where d.order_id=orders.id and d.status in ('retirada','entregue','cancelada'))
 order by created_at,id limit 100) o
 ),'[]'::jsonb);
end $orders$;

-- Narrow preparation transition only; retain the original manager RPC unchanged.
-- iFood/partner actions, acceptance, completion and printing remain denied here.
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
-- The shared client asks once per authenticated identity and periodically for revocation.
-- A revoked staff account must never fall back to an ordinary merchant workspace.
create or replace function public.pitacco_staff_session_route()
returns jsonb language plpgsql stable security definer set search_path='' as $route$
declare actor uuid:=auth.uid(); workspaces jsonb;
begin
 if actor is null or not exists(select 1 from auth.sessions s join auth.users u on u.id=s.user_id
 where s.user_id=actor and s.id::text=auth.jwt()->>'session_id' and (u.banned_until is null or u.banned_until<=now()))
 then raise exception 'Sessão inválida' using errcode='42501';end if;
 if not exists(select 1 from pitacco_private.staff_restricted_identities where user_id=actor) then
  return jsonb_build_object('mode','legacy');
 end if;
 workspaces:=public.pitacco_staff_workspaces();
 return jsonb_build_object('mode','staff','workspaces',workspaces);
end $route$;
revoke all on function public.pitacco_staff_session_route() from public,anon,authenticated;
grant execute on function public.pitacco_staff_session_route() to authenticated;

-- A separate permission, separate projection and bounded history. Never return
-- receipt, gross, payment, customer, free-text notes or contact data.
create or replace function public.pitacco_staff_order_history(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $staff_history$
begin
 if not coalesce(pitacco_private.staff_has_capability(p_store,'orders.view'),false)
 or not coalesce(pitacco_private.staff_has_capability(p_store,'orders.history'),false)
 then raise exception 'Sem permissão' using errcode='42501';end if;
 return coalesce((
 select jsonb_agg(jsonb_build_object('id',o.id,
 'number',left(coalesce(nullif(o.receipt->>'display_number',''),o.id::text),80),
 'source',o.source,'status',o.status,'stage',o.preparation_status,'created_at',o.created_at,
 'can_reprint',o.source='proprio' and o.status='accepted' and pitacco_private.staff_has_capability(p_store,'orders.reprint'))
 order by o.created_at desc,o.id desc)
 from (select id,receipt,source,status,preparation_status,created_at from public.orders
 where store_id=p_store and created_at>=now()-interval '30 days'
 and (status in ('cancelled','rejected') or (status='accepted' and preparation_status='completed'))
 order by created_at desc,id desc limit 100) o
 ),'[]'::jsonb);
end $staff_history$;
revoke all on function public.pitacco_staff_order_history(uuid) from public,anon,authenticated;
grant execute on function public.pitacco_staff_order_history(uuid) to authenticated;


-- Cancellation: clone the current audited manager routine into a private entrypoint,
-- replacing only its authorization and adding a conservative no-collection guard.
-- Fail closed on an unexpected legacy definition; never grant manager membership.
do $staff_cancel_install$
declare def text:=pg_get_functiondef('public.pitacco_cancel_active_order(uuid,text)'::regprocedure);
 signature text:='FUNCTION public.pitacco_cancel_active_order(p_order uuid, p_reason text)';
 gate text:='id=p_order and public.is_store_manager(store_id)';
begin
 if strpos(def,signature)=0 or strpos(def,gate)=0
 or strpos(def,'perform 1 from public.deliveries where order_id=o.id and store_id=o.store_id for update;')=0
 then raise exception 'Unexpected legacy cancellation definition';end if;
 def:=replace(def,signature,'FUNCTION pitacco_private.staff_cancel_order_core(p_store uuid, p_order uuid, p_reason text)');
 def:=replace(def,gate,'id=p_order and store_id=p_store and pitacco_private.staff_has_capability(p_store,''orders.cancel'') and pitacco_private.staff_has_capability(p_store,''orders.view'')');
 def:=replace(def,'perform 1 from public.deliveries where order_id=o.id and store_id=o.store_id for update;',
 'perform 1 from public.deliveries where order_id=o.id and store_id=o.store_id for update;
 if exists(select 1 from public.deliveries where order_id=o.id and store_id=o.store_id and status=''retirada'') then raise exception ''Pedido já coletado; solicite revisão do gestor'';end if;');
 execute def;
end $staff_cancel_install$;
revoke all on function pitacco_private.staff_cancel_order_core(uuid,uuid,text) from public,anon,authenticated,service_role;
create or replace function public.pitacco_staff_cancel_order(p_store uuid,p_order uuid,p_reason text)
returns void language plpgsql security definer set search_path='' as $staff_cancel$
begin
 if auth.uid() is null then raise exception 'Sem permissão' using errcode='42501';end if;
 -- Same lock order as preparation, before touching the order; revoke/edit serialize.
 perform 1 from pitacco_private.staff_access_proposals p join pitacco_private.staff_access_bindings b on b.proposal_id=p.id
 where p.store_id=p_store and b.user_id=auth.uid() for share of p,b;
 if not coalesce(pitacco_private.staff_has_capability(p_store,'orders.cancel'),false)
 or not coalesce(pitacco_private.staff_has_capability(p_store,'orders.view'),false)
 then raise exception 'Sem permissão' using errcode='42501';end if;
 perform pitacco_private.staff_cancel_order_core(p_store,p_order,p_reason);
end $staff_cancel$;
revoke all on function public.pitacco_staff_cancel_order(uuid,uuid,text) from public,anon,authenticated;
grant execute on function public.pitacco_staff_cancel_order(uuid,uuid,text) to authenticated;


-- Dispatch read-only workspace: intentionally no addresses, customer details,
-- location, payment, courier contact, or ability to change delivery state.
create or replace function public.pitacco_staff_delivery_board(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $staff_deliveries$
begin
 if not coalesce(pitacco_private.staff_has_capability(p_store,'delivery.view'),false)
 then raise exception 'Sem permissão' using errcode='42501';end if;
 return coalesce((
 select jsonb_agg(jsonb_build_object('id',d.id,'order_id',d.order_id,
 'number',left(coalesce(nullif(o.receipt->>'display_number',''),d.order_id::text),80),
 'status',d.status,'source',d.source,'provider',d.logistics_provider,
 'assigned',d.courier_id is not null,'updated_at',d.updated_at,
 'courier_id',case when pitacco_private.staff_has_capability(p_store,'delivery.assign') or pitacco_private.staff_has_capability(p_store,'delivery.manage') then d.courier_id end,
 'can_dispatch',d.source='proprio' and d.logistics_provider='loja' and d.status in ('pendente','atribuida','aceita')
 and d.collected_at is null and d.capacity_released_at is null and coalesce(d.external_delivery_status,'') not in ('SHIPPING_REQUESTING','SHIPPING_SUBMITTED','SHIPPING_UNCERTAIN')
 and o.status='accepted' and o.preparation_status='ready'
 and (d.batch_id is null or exists(select 1 from public.delivery_batches b where b.id=d.batch_id and b.store_id=p_store and b.departed_at is null and b.completed_at is null))
 and (pitacco_private.staff_has_capability(p_store,'delivery.assign') or pitacco_private.staff_has_capability(p_store,'delivery.manage')),
 'hold',d.manual_dispatch_hold) order by d.updated_at desc,d.id)
 from (select id,order_id,status,source,logistics_provider,courier_id,updated_at,collected_at,capacity_released_at,external_delivery_status,batch_id,manual_dispatch_hold
 from public.deliveries where store_id=p_store and status not in ('entregue','cancelada')
 order by updated_at desc,id limit 100) d
 join public.orders o on o.id=d.order_id and o.store_id=p_store
 ),'[]'::jsonb);
end $staff_deliveries$;
revoke all on function public.pitacco_staff_delivery_board(uuid) from public,anon,authenticated;
grant execute on function public.pitacco_staff_delivery_board(uuid) to authenticated;


-- Independent read-only administrative views. Explicit projections: no raw
-- product costs, recipes, financial ledger, customer addresses or device tokens.
-- No dynamic SQL, no membership elevation, no write permissions.

-- Only unpaid own pickup orders explicitly payable in cash; never a gateway
-- confirmation, marketplace payment, Fiado, or a courier collection.
create or replace function pitacco_private.staff_cash_pickup_eligible(o public.orders)
returns boolean language sql stable security definer set search_path='' as $cash_eligible$
 select coalesce(o.source='proprio' and o.status='accepted' and o.gross>0
 and o.receipt->>'logistics'='retirada' and o.receipt->>'payment'='dinheiro'
 and coalesce(o.receipt->>'point_of_sale','false')<>'true'
 and coalesce(o.receipt->>'merchant_sale_mode','')<>'balcao'
 and coalesce(o.receipt->>'payment_confirmed','false')<>'true'
 and coalesce(o.receipt->>'paid','false')<>'true'
 and coalesce(o.receipt->>'is_paid','false')<>'true'
 and coalesce(o.receipt->'courier_collection'->>'received','false')<>'true'
 and lower(coalesce(o.receipt->>'payment_status','')) not in ('paid','approved','captured','confirmed','settled','pago','aprovado','confirmado')
 and not exists(select 1 from public.deliveries d where d.order_id=o.id)
 and not exists(select 1 from public.manual_payments m where m.order_id=o.id)
 and not exists(select 1 from public.store_payment_receipts r where r.order_id=o.id),false);
$cash_eligible$;
revoke all on function pitacco_private.staff_cash_pickup_eligible(public.orders) from public,anon,authenticated,service_role;


-- Separate merchant-owned annotations; never change the customer's device
-- identity, verified telephone, saved addresses, or loyalty/credit records.
create table if not exists pitacco_private.staff_customer_notes (
 store_id uuid not null references public.stores(id) on delete cascade,
 phone text not null check(phone ~ '^[0-9]{10,11}$'),
 note text not null check(char_length(note)<=240),
 revision integer not null default 1 check(revision>0),
 updated_by uuid not null references auth.users(id),
 updated_at timestamptz not null default now(),
 primary key(store_id,phone)
);
alter table pitacco_private.staff_customer_notes enable row level security;
revoke all on table pitacco_private.staff_customer_notes from public,anon,authenticated,service_role;


-- Supervisors may revoke operational access only. Never modify privileged
-- colleagues, their own accounts, store owners, or grant any capability.
create or replace function pitacco_private.staff_operational_revoke_allowed(p_permissions text[])
returns boolean language sql immutable set search_path='' as $operational$
 select cardinality(p_permissions)>0 and p_permissions<@array['orders.view','orders.create','orders.accept','orders.prepare','orders.cancel','orders.history','orders.reprint','delivery.view','delivery.assign','delivery.manage','catalog.view','inventory.view','inventory.manage','customers.view','cash.view','cash.manage']::text[];
$operational$;
revoke all on function pitacco_private.staff_operational_revoke_allowed(text[]) from public,anon,authenticated,service_role;

create or replace function public.pitacco_staff_read_module(p_store uuid,p_module text,p_offset integer default 0)
returns jsonb language plpgsql stable security definer set search_path='' as $staff_read_module$
declare result jsonb;
begin
 if p_module is null or p_module not in ('catalog.view','inventory.view','customers.view','reports.view','cash.view','finance.view','cash.manage','couriers.manage','orders.create','store.settings','customers.manage','loyalty.manage','integrations.manage','staff.manage')
 or not coalesce(pitacco_private.staff_has_capability(p_store,p_module),false)
 then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_offset is null or p_offset not between 0 and 1000000 then raise exception 'Página inválida' using errcode='22023';end if;
 case p_module
 when 'catalog.view' then
  select coalesce(jsonb_agg(jsonb_build_object('id',p.id,'name',p.name,'price',p.price,'active',p.menu_active) order by p.name,p.id),'[]'::jsonb) into result
  from (select id,name,price,menu_active from public.products where store_id=p_store order by name,id limit 50 offset p_offset) p;
 when 'inventory.view' then
  select coalesce(jsonb_agg(jsonb_build_object('id',i.id,'name',i.name,'unit',i.unit,'balance',i.balance,'minimum',i.minimum) order by i.name,i.id),'[]'::jsonb) into result
  from (select id,name,unit,balance,minimum from public.pitacco_ingredients where store_id=p_store order by name,id limit 50 offset p_offset) i;
 when 'customers.view' then
  -- Same own-channel boundary as the merchant CRM. Only basic contact fields,
  -- not marketplace customers, order contents, purchase value or saved addresses.
  with own_rows as (
   select customer_key,customer_name name,phone,created_at last_at from pitacco_private.merchant_customer_order_rows(p_store)
   union all
   select 'phone:'||phone,name,phone,updated_at from public.pitacco_v2_customer_profiles
   where store_id=p_store and phone ~ '^[1-9][0-9](9[0-9]{8}|[2-9][0-9]{7})$'

  ), latest as (
   select distinct on(customer_key) customer_key,name,phone,last_at from own_rows order by customer_key,last_at desc nulls last,name
  ), page as (
   select * from latest order by last_at desc nulls last,customer_key limit 50 offset p_offset
  )
  select coalesce(jsonb_agg(jsonb_build_object('id',customer_key,'name',name,'phone',phone) order by last_at desc nulls last,customer_key),'[]'::jsonb) into result from page;
 when 'reports.view' then
  -- Gross sales aggregates only. This is not the cashflow or profit ledger.
  select coalesce(jsonb_agg(jsonb_build_object('id',s.sale_date::text,'day',s.sale_date,'orders',s.entries,'gross',s.gross) order by s.sale_date desc),'[]'::jsonb) into result
  from (select (created_at at time zone 'America/Sao_Paulo')::date as sale_date,count(*) entries,sum(gross) gross
  from public.orders where store_id=p_store and status in ('accepted','historical')
  and created_at>=(((now() at time zone 'America/Sao_Paulo')::date-29)::timestamp at time zone 'America/Sao_Paulo')
  and created_at<(((now() at time zone 'America/Sao_Paulo')::date+1)::timestamp at time zone 'America/Sao_Paulo')
  group by 1 order by 1 desc limit 50 offset p_offset) s;

 when 'cash.view' then
  -- Recorded receipts, not drawer cash or orders merely marked as accepted.
  select coalesce(jsonb_agg(jsonb_build_object('id',s.receipt_date::text,'day',s.receipt_date,'entries',s.entries,'amount',s.amount) order by s.receipt_date desc),'[]'::jsonb) into result
  from (select (recorded_at at time zone 'America/Sao_Paulo')::date as receipt_date,count(*) as entries,sum(amount) as amount
  from public.store_payment_receipts where store_id=p_store
  and recorded_at>=(((now() at time zone 'America/Sao_Paulo')::date-29)::timestamp at time zone 'America/Sao_Paulo')
  and recorded_at<(((now() at time zone 'America/Sao_Paulo')::date+1)::timestamp at time zone 'America/Sao_Paulo')
  group by 1 order by 1 desc limit 50 offset p_offset) s;
 when 'finance.view' then
  -- Accrual and receipts are separate measures; do not add them together.
  with bounds as (
   select (((now() at time zone 'America/Sao_Paulo')::date-29)::timestamp at time zone 'America/Sao_Paulo') as start_at,
   (((now() at time zone 'America/Sao_Paulo')::date+1)::timestamp at time zone 'America/Sao_Paulo') as end_at
  ), metrics as (
   select 1 as rank_value,'vendas'::text as metric,coalesce(sum(o.gross),0) as amount,count(*) as entries from public.orders o cross join bounds b
   where o.store_id=p_store and o.status in ('accepted','historical') and o.created_at>=b.start_at and o.created_at<b.end_at
   union all select 2,'taxas',coalesce(sum(o.fees),0),count(*) from public.orders o cross join bounds b
   where o.store_id=p_store and o.status in ('accepted','historical') and o.created_at>=b.start_at and o.created_at<b.end_at
   union all select 3,'recebimentos',coalesce(sum(r.amount),0),count(*) from public.store_payment_receipts r cross join bounds b
   where r.store_id=p_store and r.recorded_at>=b.start_at and r.recorded_at<b.end_at
   union all select 4,'despesas',coalesce(sum(e.amount),0),count(*) from public.expenses e cross join bounds b
   where e.store_id=p_store and e.created_at>=b.start_at and e.created_at<b.end_at
   union all select 5,'acertos_entregadores',coalesce(sum(p.amount),0),count(*) from public.pitacco_courier_payouts p cross join bounds b
   where p.store_id=p_store and p.created_at>=b.start_at and p.created_at<b.end_at
  ), page as (select * from metrics order by rank_value limit 50 offset p_offset)
  select coalesce(jsonb_agg(jsonb_build_object('id',metric,'metric',metric,'amount',amount,'entries',entries) order by rank_value),'[]'::jsonb) into result from page;

 when 'cash.manage' then
  if not coalesce(pitacco_private.staff_has_capability(p_store,'cash.view'),false) then raise exception 'Sem permissão' using errcode='42501';end if;
  select coalesce(jsonb_agg(jsonb_build_object('id',o.id,'number',left(coalesce(nullif(o.receipt->>'display_number',''),o.id::text),80),'amount',o.gross) order by o.created_at desc,o.id),'[]'::jsonb) into result
  from (select x.* from public.orders x where x.store_id=p_store and pitacco_private.staff_cash_pickup_eligible(x)
  order by x.created_at desc,x.id limit 50 offset p_offset) o;
 when 'couriers.manage' then
  select coalesce(jsonb_agg(jsonb_build_object('id',c.id,'name',c.name,'active',c.active,'available',c.available) order by c.name,c.id),'[]'::jsonb) into result
  from (select id,name,active,available from public.couriers where store_id=p_store and fleet_type='propria' order by name,id limit 50 offset p_offset) c;

 when 'orders.create' then
  if not coalesce(pitacco_private.staff_has_capability(p_store,'orders.view'),false) then raise exception 'Sem permissão' using errcode='42501';end if;
  select coalesce(jsonb_agg(jsonb_build_object('id',p.id,'name',p.name,'price',p.price) order by p.name,p.id),'[]'::jsonb) into result
  from (select p.id,p.name,p.price from public.products p where p.store_id=p_store and p.menu_active
  and not exists(select 1 from public.product_option_groups g where g.store_id=p_store and g.product_id=p.id and g.enabled)
  order by p.name,p.id limit 50 offset p_offset) p;
 when 'store.settings' then
  select coalesce(jsonb_agg(jsonb_build_object('id',h.store_id,'name','Cardápio digital','paused',h.paused,'revision',h.revision,'accepts_scheduled',h.accepts_scheduled)),'[]'::jsonb) into result
  from (select store_id,paused,revision,accepts_scheduled from public.pitacco_store_hours where store_id=p_store limit 1 offset p_offset) h;

 when 'customers.manage' then
  if not coalesce(pitacco_private.staff_has_capability(p_store,'customers.view'),false) then raise exception 'Sem permissão' using errcode='42501';end if;
  with own_rows as (
   select phone,customer_name as name,created_at as last_at from pitacco_private.merchant_customer_order_rows(p_store) where phone ~ '^[0-9]{10,11}$'
   union all select phone,name,updated_at from public.pitacco_v2_customer_profiles where store_id=p_store and phone ~ '^[0-9]{10,11}$'
  ), latest as (
   select distinct on(phone) phone,name,last_at from own_rows order by phone,last_at desc nulls last,name
  ), page as (select * from latest order by last_at desc nulls last,phone limit 50 offset p_offset)
  select coalesce(jsonb_agg(jsonb_build_object('id',p.phone,'name',p.name,'phone',p.phone,'note',coalesce(n.note,''),'revision',coalesce(n.revision,0)) order by p.last_at desc nulls last,p.phone),'[]'::jsonb)
  into result from page p left join pitacco_private.staff_customer_notes n on n.store_id=p_store and n.phone=p.phone;
 when 'loyalty.manage' then
  if not pitacco_private.loyalty_available(p_store) then return '[]'::jsonb;end if;
  select coalesce(jsonb_agg(jsonb_build_object('id',c.id,'name',c.code,'title',c.title,'active',c.active) order by c.code,c.id),'[]'::jsonb) into result
  from (select id,code,title,active from public.loyalty_coupons where store_id=p_store and kind='coupon' and target_customer_id is null and reward_request_id is null order by code,id limit 50 offset p_offset) c;

 when 'integrations.manage' then
  -- Configuration indicators are not a connectivity test. Never return merchant
  -- identifiers, credentials, OAuth data, or payment keys.
  with items as (
   select 'provider:'||p.provider as id,p.provider as name,'payment'::text as kind,case when p.requested_enabled then 'requested_enabled' else 'not_requested' end as state,false as can_withdraw
   from public.pitacco_store_payment_providers p where p.store_id=p_store
   union all
   select 'ifood:configuration','iFood','marketplace',case when exists(select 1 from pitacco_private.ifood_merchants m where m.store_id=p_store and m.enabled and not m.test_only) then 'configured' else 'not_configured' end,false
   union all
   select r.id::text,'Solicitação iFood','ifood_request',r.state,r.state='pending' and r.reviewed_by is null
   from pitacco_private.ifood_central_requests r where r.store_id=p_store
  ), page as (select * from items order by kind,id limit 50 offset p_offset)
  select coalesce(jsonb_agg(jsonb_build_object('id',id,'name',name,'kind',kind,'state',state,'can_withdraw',can_withdraw) order by kind,id),'[]'::jsonb) into result from page;
 when 'staff.manage' then
  select coalesce(jsonb_agg(jsonb_build_object('id',p.id,'name',p.display_name,'revision',p.revision,'active',b.proposal_revision=p.revision) order by p.display_name,p.id),'[]'::jsonb) into result
  from (select x.* from pitacco_private.staff_access_proposals x where x.store_id=p_store and x.status='pending'
  and pitacco_private.staff_operational_revoke_allowed(x.permissions)
  and exists(select 1 from pitacco_private.staff_access_bindings y where y.proposal_id=x.id and y.proposal_revision=x.revision and y.user_id<>auth.uid())
  order by x.display_name,x.id limit 50 offset p_offset) p
  join pitacco_private.staff_access_bindings b on b.proposal_id=p.id and b.proposal_revision=p.revision;
 end case;
 return result;
end $staff_read_module$;
revoke all on function public.pitacco_staff_read_module(uuid,text,integer) from public,anon,authenticated;
grant execute on function public.pitacco_staff_read_module(uuid,text,integer) to authenticated;


-- Scoped manual movements preserve the existing stock ledger and its balance trigger.
create or replace function public.pitacco_staff_stock_movement(p_store uuid,p_ingredient uuid,p_attempt uuid,p_quantity numeric,p_reason text)
returns void language plpgsql security definer set search_path='' as $staff_stock$
declare actor_id uuid:=auth.uid(); reason_value text:=btrim(coalesce(p_reason,'')); existing public.pitacco_stock_movements%rowtype;
begin
 if actor_id is null then raise exception 'Sem permissão' using errcode='42501';end if;
 perform 1 from pitacco_private.staff_access_proposals p join pitacco_private.staff_access_bindings b on b.proposal_id=p.id
 where p.store_id=p_store and b.user_id=actor_id for share of p,b;
 if not coalesce(pitacco_private.staff_has_capability(p_store,'inventory.manage'),false)
 or not coalesce(pitacco_private.staff_has_capability(p_store,'inventory.view'),false)
 then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_attempt is null or p_quantity is null or p_quantity='NaN'::numeric or abs(p_quantity)>1000000
 or p_quantity=0 or round(p_quantity,3)<>p_quantity or char_length(reason_value) not between 3 and 240
 then raise exception 'Movimentação inválida' using errcode='22023';end if;
 perform 1 from public.pitacco_ingredients where id=p_ingredient and store_id=p_store for update;
 if not found then raise exception 'Insumo indisponível' using errcode='42501';end if;
 insert into public.pitacco_stock_movements(id,store_id,ingredient_id,quantity,reason,actor)
 values(p_attempt,p_store,p_ingredient,p_quantity,reason_value,actor_id) on conflict(id) do nothing;
 if not found then
  select * into existing from public.pitacco_stock_movements where id=p_attempt;
  if not found or existing.store_id is distinct from p_store or existing.ingredient_id is distinct from p_ingredient
  or existing.actor is distinct from actor_id or existing.quantity is distinct from p_quantity or existing.reason is distinct from reason_value
  or existing.order_id is not null then raise exception 'Movimentação indisponível' using errcode='42501';end if;
 end if;
end $staff_stock$;
revoke all on function public.pitacco_staff_stock_movement(uuid,uuid,uuid,numeric,text) from public,anon,authenticated;
grant execute on function public.pitacco_staff_stock_movement(uuid,uuid,uuid,numeric,text) to authenticated;


-- Reuse the current canonical acceptance routine, not a new printer or checkout.
-- Only the private authorization entrypoint differs; legacy and automatic paths stay intact.
do $staff_accept_install$
declare def text:=pg_get_functiondef('pitacco_private.accept_own_with_schedule(uuid,boolean)'::regprocedure);
 signature text:='FUNCTION pitacco_private.accept_own_with_schedule(p_order uuid, p_manual boolean)';
 permission_anchor constant text:=$a$if not (public.can_access_store(o.store_id) or coalesce(auth.jwt()->>'role','') = 'service_role') then raise exception 'Sem permissão para aceitar o pedido'; end if;$a$;
 source_anchor constant text:=$a$if o.source <> 'proprio' then$a$;
 guard constant text:=$g$if auth.uid() is null or o.store_id is distinct from p_store
 or not coalesce(pitacco_private.staff_has_capability(p_store,'orders.view'),false)
 or not coalesce(pitacco_private.staff_has_capability(p_store,'orders.accept'),false)
 or o.scheduled_for is not null or lower(coalesce(o.receipt->>'payment',''))='fiado'
 then raise exception 'Pedido indisponível para aceite por funcionário' using errcode='42501';end if;$g$;
begin
 if strpos(def,signature)=0 or strpos(def,source_anchor)=0 then raise exception 'Unexpected acceptance definition';end if;
 def:=replace(def,signature,'FUNCTION pitacco_private.staff_accept_own_core(p_order uuid, p_manual boolean, p_store uuid)');
 -- The historical test fixture does not include this legacy permission check.
 if strpos(def,permission_anchor)>0 then def:=replace(def,permission_anchor,guard);
 else def:=replace(def,source_anchor,guard||E'\n '||source_anchor);end if;
 execute def;
end $staff_accept_install$;
revoke all on function pitacco_private.staff_accept_own_core(uuid,boolean,uuid) from public,anon,authenticated,service_role;
create or replace function public.pitacco_staff_decide_order(p_store uuid,p_order uuid,p_decision text,p_reason text default null)
returns void language plpgsql security definer set search_path='' as $staff_decide$
declare target public.orders%rowtype; actor_id uuid:=auth.uid(); reason_value text:=public.dg_clean_text(btrim(coalesce(p_reason,'')));
begin
 if actor_id is null then raise exception 'Sem permissão' using errcode='42501';end if;
 perform 1 from pitacco_private.staff_access_proposals p join pitacco_private.staff_access_bindings b on b.proposal_id=p.id
 where p.store_id=p_store and b.user_id=actor_id for share of p,b;
 if not coalesce(pitacco_private.staff_has_capability(p_store,'orders.accept'),false)
 or not coalesce(pitacco_private.staff_has_capability(p_store,'orders.view'),false)
 then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_decision is null or p_decision not in ('accept','reject') then raise exception 'Decisão inválida' using errcode='22023';end if;
 select * into target from public.orders where id=p_order and store_id=p_store for update;
 if not found or target.source is distinct from 'proprio' or target.scheduled_for is not null
 or lower(coalesce(target.receipt->>'payment',''))='fiado'
 then raise exception 'Pedido indisponível para decisão por funcionário' using errcode='42501';end if;
 if p_decision='accept' then
  perform pitacco_private.staff_accept_own_core(p_order,true,p_store);
  return;
 end if;
 if char_length(reason_value) not between 3 and 240 then raise exception 'Informe o motivo da recusa' using errcode='22023';end if;
 if target.status='rejected' then return;end if;
 if target.status<>'pending' or exists(select 1 from public.manual_payments where order_id=p_order)
 or exists(select 1 from public.store_payment_receipts where order_id=p_order)
 or exists(select 1 from public.deliveries where order_id=p_order)
 then raise exception 'O pedido não pode ser recusado';end if;
 update public.orders set status='rejected' where id=p_order and store_id=p_store;
 insert into public.operation_audit(store_id,order_id,actor,action,details)
 values(p_store,p_order,actor_id,'order_rejected',jsonb_build_object('reason',reason_value,'access','staff'));
end $staff_decide$;
revoke all on function public.pitacco_staff_decide_order(uuid,uuid,text,text) from public,anon,authenticated;
grant execute on function public.pitacco_staff_decide_order(uuid,uuid,text,text) to authenticated;


-- Explicit second copy through the existing queue, never through a new device.
do $staff_reprint_install$
declare def text:=pg_get_functiondef('public.reprint_order(uuid,uuid,text)'::regprocedure);
 signature text:='FUNCTION public.reprint_order(p_order uuid, p_request uuid, p_reason text)';
 gate text:='not found or not public.is_store_manager(o.store_id)';
begin
 if strpos(def,signature)=0 or strpos(def,gate)=0 then raise exception 'Unexpected reprint definition';end if;
 def:=replace(def,signature,'FUNCTION pitacco_private.staff_reprint_core(p_order uuid, p_request uuid, p_reason text, p_store uuid)');
 def:=replace(def,gate,'not found or o.store_id is distinct from p_store or o.source is distinct from ''proprio'' or not coalesce(pitacco_private.staff_has_capability(p_store,''orders.reprint''),false) or not coalesce(pitacco_private.staff_has_capability(p_store,''orders.view''),false)');
 execute def;
end $staff_reprint_install$;
revoke all on function pitacco_private.staff_reprint_core(uuid,uuid,text,uuid) from public,anon,authenticated,service_role;
create or replace function public.pitacco_staff_reprint_order(p_store uuid,p_order uuid,p_request uuid,p_reason text)
returns void language plpgsql security definer set search_path='' as $staff_reprint$
declare target public.orders%rowtype; actor_id uuid:=auth.uid(); reason_value text:=btrim(coalesce(p_reason,''));
begin
 if actor_id is null then raise exception 'Sem permissão' using errcode='42501';end if;
 perform 1 from pitacco_private.staff_access_proposals p join pitacco_private.staff_access_bindings b on b.proposal_id=p.id
 where p.store_id=p_store and b.user_id=actor_id for share of p,b;
 if not coalesce(pitacco_private.staff_has_capability(p_store,'orders.reprint'),false)
 or not coalesce(pitacco_private.staff_has_capability(p_store,'orders.view'),false)
 then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_request is null or p_request='00000000-0000-0000-0000-000000000000'::uuid or char_length(reason_value) not between 5 and 240 then
 raise exception 'Motivo ou solicitação inválida' using errcode='22023';end if;
 select * into target from public.orders where id=p_order and store_id=p_store for update;
 if not found or target.source is distinct from 'proprio' or target.status<>'accepted'
 or (target.preparation_status='completed' and not coalesce(pitacco_private.staff_has_capability(p_store,'orders.history'),false))
 then raise exception 'Pedido indisponível' using errcode='42501';end if;
 -- Do not expose receipt data, printer settings, claims, or device binding to staff.
 perform pitacco_private.staff_reprint_core(p_order,p_request,reason_value,p_store);
end $staff_reprint$;
revoke all on function public.pitacco_staff_reprint_order(uuid,uuid,uuid,text) from public,anon,authenticated;
grant execute on function public.pitacco_staff_reprint_order(uuid,uuid,uuid,text) to authenticated;


-- Reuse the canonical route capacity and confirmation logic, without making
-- employees members of the legacy manager role or enabling automatic dispatch.
do $staff_dispatch_install$
declare def text:=pg_get_functiondef('public.dg_assign_route(uuid,uuid,boolean,boolean)'::regprocedure);
 signature text:='FUNCTION public.dg_assign_route(d uuid, c uuid, confirmed boolean, automatic boolean DEFAULT false)';
 gate text:=$g$if not (public.can_access_store(s) or coalesce(auth.jwt()->>'role','') = 'service_role' or (automatic and auth.uid() is null)) then raise exception 'Sem permissão para atribuir entregador'; end if;$g$;
begin
 if strpos(def,signature)=0 or strpos(def,gate)=0 then raise exception 'Unexpected assignment definition';end if;
 def:=replace(def,signature,'FUNCTION pitacco_private.staff_assign_route(d uuid, c uuid, confirmed boolean, automatic boolean, p_store uuid)');
 def:=replace(def,gate,$g$if automatic or s is distinct from p_store or not coalesce(pitacco_private.staff_has_capability(p_store,'delivery.view'),false) or not coalesce(pitacco_private.staff_has_capability(p_store,'delivery.assign'),false) then raise exception 'Sem permissão' using errcode='42501';end if;$g$);
 execute def;
 def:=pg_get_functiondef('public.pitacco_manage_own_delivery(uuid,uuid,uuid,text,boolean)'::regprocedure);
 signature:='FUNCTION public.pitacco_manage_own_delivery(p_delivery uuid, p_expected_courier uuid, p_new_courier uuid, p_action text, p_confirm_deviation boolean DEFAULT false)';
 gate:='s is null or auth.uid() is null or not public.is_store_manager(s)';
 if strpos(def,signature)=0 or strpos(def,gate)=0 or strpos(def,'public.dg_assign_route(d.id,p_new_courier,p_confirm_deviation,false)')=0 then raise exception 'Unexpected delivery management definition';end if;
 def:=replace(def,signature,'FUNCTION pitacco_private.staff_manage_delivery(p_delivery uuid, p_expected_courier uuid, p_new_courier uuid, p_action text, p_confirm_deviation boolean, p_store uuid)');
 def:=replace(def,gate,$g$s is distinct from p_store or auth.uid() is null or not coalesce(pitacco_private.staff_has_capability(p_store,'delivery.view'),false) or not coalesce(pitacco_private.staff_has_capability(p_store,case when p_action='reassign' then 'delivery.assign' else 'delivery.manage' end),false)$g$);
 def:=replace(def,'public.dg_assign_route(d.id,p_new_courier,p_confirm_deviation,false)','pitacco_private.staff_assign_route(d.id,p_new_courier,p_confirm_deviation,false,p_store)');
 execute def;
end $staff_dispatch_install$;
revoke all on function pitacco_private.staff_assign_route(uuid,uuid,boolean,boolean,uuid),pitacco_private.staff_manage_delivery(uuid,uuid,uuid,text,boolean,uuid) from public,anon,authenticated,service_role;
create or replace function public.pitacco_staff_dispatch_couriers(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $staff_couriers$
begin
 if not coalesce(pitacco_private.staff_has_capability(p_store,'delivery.view'),false)
 or not coalesce(pitacco_private.staff_has_capability(p_store,'delivery.assign'),false)
 then raise exception 'Sem permissão' using errcode='42501';end if;
 return coalesce((select jsonb_agg(jsonb_build_object('id',c.id,'name',c.name) order by c.name,c.id)
 from (select id,name from public.couriers where store_id=p_store and fleet_type='propria' and active and available order by name,id limit 100) c),'[]'::jsonb);
end $staff_couriers$;
create or replace function public.pitacco_staff_dispatch_action(p_store uuid,p_delivery uuid,p_expected uuid,p_new uuid,p_action text,p_confirm boolean default false)
returns void language plpgsql security definer set search_path='' as $staff_dispatch$
declare actor_id uuid:=auth.uid(); target public.deliveries%rowtype; capability text;
begin
 if actor_id is null or p_action is null or p_action not in ('assign','reassign','remove','resume') or p_confirm is null then raise exception 'Ação inválida' using errcode='42501';end if;
 capability:=case when p_action in ('assign','reassign') then 'delivery.assign' else 'delivery.manage' end;
 perform 1 from pitacco_private.staff_access_proposals p join pitacco_private.staff_access_bindings b on b.proposal_id=p.id
 where p.store_id=p_store and b.user_id=actor_id for share of p,b;
 if not coalesce(pitacco_private.staff_has_capability(p_store,'delivery.view'),false)
 or not coalesce(pitacco_private.staff_has_capability(p_store,capability),false)
 then raise exception 'Sem permissão' using errcode='42501';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_store::text,13));
 -- Canonical assignment locks the courier before the delivery. Preserve this lock order.
 if p_action in ('assign','reassign') then
  perform 1 from public.couriers where id=p_new and store_id=p_store and fleet_type='propria' and active and available for update;
  if not found then raise exception 'Entregador indisponível' using errcode='42501';end if;
 elsif p_new is not null then raise exception 'Ação inválida';end if;
 select * into target from public.deliveries where id=p_delivery and store_id=p_store for update;
 if not found or target.source is distinct from 'proprio' or target.logistics_provider is distinct from 'loja'
 or target.order_id is null or target.courier_id is distinct from p_expected
 or target.status not in ('pendente','atribuida','aceita') or target.collected_at is not null or target.capacity_released_at is not null
 or coalesce(target.external_delivery_status,'') in ('SHIPPING_REQUESTING','SHIPPING_SUBMITTED','SHIPPING_UNCERTAIN')
 then raise exception 'Entrega indisponível ou alterada' using errcode='42501';end if;
 if not exists(select 1 from public.orders o where o.id=target.order_id and o.store_id=p_store and o.status='accepted' and o.preparation_status='ready')
 then raise exception 'Pedido não está pronto';end if;
 if p_action='assign' then
  if p_expected is not null or target.status<>'pendente' or target.batch_id is not null then raise exception 'Entrega já alocada';end if;
  perform pitacco_private.staff_assign_route(p_delivery,p_new,p_confirm,false,p_store);
 else
  perform pitacco_private.staff_manage_delivery(p_delivery,p_expected,p_new,p_action,p_confirm,p_store);
 end if;
end $staff_dispatch$;
revoke all on function public.pitacco_staff_dispatch_couriers(uuid),public.pitacco_staff_dispatch_action(uuid,uuid,uuid,uuid,text,boolean) from public,anon,authenticated;
grant execute on function public.pitacco_staff_dispatch_couriers(uuid),public.pitacco_staff_dispatch_action(uuid,uuid,uuid,uuid,text,boolean) to authenticated;


-- Narrow product availability operation. No product creation, cost, price,
-- complement, inventory recipe, or photo changes are granted by this RPC.
create or replace function public.pitacco_staff_product_visibility(p_store uuid,p_product uuid,p_expected boolean,p_active boolean)
returns void language plpgsql security definer set search_path='' as $staff_product_visibility$
declare actor_id uuid:=auth.uid(); target public.products%rowtype;
begin
 if actor_id is null or p_expected is null or p_active is null then raise exception 'Sem permissão' using errcode='42501';end if;
 perform 1 from pitacco_private.staff_access_proposals p join pitacco_private.staff_access_bindings b on b.proposal_id=p.id
 where p.store_id=p_store and b.user_id=actor_id for share of p,b;
 if not coalesce(pitacco_private.staff_has_capability(p_store,'catalog.view'),false)
 or not coalesce(pitacco_private.staff_has_capability(p_store,'catalog.manage'),false)
 then raise exception 'Sem permissão' using errcode='42501';end if;
 select * into target from public.products where id=p_product and store_id=p_store for update;
 if not found then raise exception 'Produto indisponível' using errcode='42501';end if;
 if target.menu_active is distinct from p_expected then raise exception 'Produto alterado; atualize o cardápio' using errcode='40001';end if;
 if target.menu_active=p_active then return;end if;
 update public.products set menu_active=p_active where id=p_product and store_id=p_store;
 insert into public.operation_audit(store_id,actor,action,details)
 values(p_store,actor_id,'staff_product_visibility',jsonb_build_object('product',p_product,'from',p_expected,'to',p_active));
end $staff_product_visibility$;
-- Expense entry only. No financial adjustment, deletion, reimbursement,
-- subscription action or payment receipt is exposed here.
create or replace function public.pitacco_staff_record_expense(p_store uuid,p_attempt uuid,p_description text,p_amount numeric)
returns void language plpgsql security definer set search_path='' as $staff_expense$
declare actor_id uuid:=auth.uid(); description_value text:=btrim(coalesce(p_description,'')); existing public.expenses%rowtype;
begin
 if actor_id is null then raise exception 'Sem permissão' using errcode='42501';end if;
 perform 1 from pitacco_private.staff_access_proposals p join pitacco_private.staff_access_bindings b on b.proposal_id=p.id
 where p.store_id=p_store and b.user_id=actor_id for share of p,b;
 if not coalesce(pitacco_private.staff_has_capability(p_store,'finance.view'),false)
 or not coalesce(pitacco_private.staff_has_capability(p_store,'finance.manage'),false)
 then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_attempt is null or p_amount is null or p_amount='NaN'::numeric or p_amount<=0 or p_amount>1000000
 or round(p_amount,2)<>p_amount or char_length(description_value) not between 3 and 240
 then raise exception 'Despesa inválida' using errcode='22023';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_attempt::text,881926));
 select * into existing from public.expenses where id=p_attempt;
 if found then
  if existing.store_id=p_store and existing.description=description_value and existing.amount=p_amount
  and exists(select 1 from public.operation_audit a where a.store_id=p_store and a.actor=actor_id and a.action='staff_expense_recorded' and a.details->>'expense'=p_attempt::text)
  then return;end if;
  raise exception 'Solicitação indisponível' using errcode='42501';
 end if;
 if exists(select 1 from public.operation_audit a where a.store_id=p_store and a.action='staff_expense_recorded' and a.details->>'expense'=p_attempt::text)
 then raise exception 'Solicitação já utilizada; solicite revisão do gestor' using errcode='42501';end if;
 insert into public.expenses(id,store_id,description,amount) values(p_attempt,p_store,description_value,p_amount);
 insert into public.operation_audit(store_id,actor,action,details)
 values(p_store,actor_id,'staff_expense_recorded',jsonb_build_object('expense',p_attempt,'amount',p_amount));
end $staff_expense$;
revoke all on function public.pitacco_staff_product_visibility(uuid,uuid,boolean,boolean),public.pitacco_staff_record_expense(uuid,uuid,text,numeric) from public,anon,authenticated;
grant execute on function public.pitacco_staff_product_visibility(uuid,uuid,boolean,boolean),public.pitacco_staff_record_expense(uuid,uuid,text,numeric) to authenticated;


do $staff_cash_install$
declare def text:=pg_get_functiondef('public.confirm_manual_payment(uuid,uuid,numeric,text)'::regprocedure);
 signature text:='FUNCTION public.confirm_manual_payment(p_order uuid, p_request uuid, p_amount numeric, p_reference text)';
 gate text:='not found or not public.is_store_manager(o.store_id)';
begin
 if strpos(def,signature)=0 or strpos(def,gate)=0 then raise exception 'Unexpected manual payment definition';end if;
 def:=replace(def,signature,'FUNCTION pitacco_private.staff_confirm_cash_core(p_order uuid, p_request uuid, p_amount numeric, p_reference text, p_store uuid)');
 def:=replace(def,gate,$g$not found or o.store_id is distinct from p_store or not coalesce(pitacco_private.staff_has_capability(p_store,'cash.view'),false) or not coalesce(pitacco_private.staff_has_capability(p_store,'cash.manage'),false)$g$);
 execute def;
end $staff_cash_install$;
revoke all on function pitacco_private.staff_confirm_cash_core(uuid,uuid,numeric,text,uuid) from public,anon,authenticated,service_role;
create or replace function public.pitacco_staff_confirm_cash(p_store uuid,p_order uuid,p_attempt uuid,p_amount numeric,p_reference text)
returns void language plpgsql security definer set search_path='' as $staff_cash$
declare target public.orders%rowtype; actor_id uuid:=auth.uid(); ref_value text:=btrim(coalesce(p_reference,''));
begin
 if actor_id is null then raise exception 'Sem permissão' using errcode='42501';end if;
 perform 1 from pitacco_private.staff_access_proposals p join pitacco_private.staff_access_bindings b on b.proposal_id=p.id
 where p.store_id=p_store and b.user_id=actor_id for share of p,b;
 if not coalesce(pitacco_private.staff_has_capability(p_store,'cash.view'),false)
 or not coalesce(pitacco_private.staff_has_capability(p_store,'cash.manage'),false)
 then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_attempt is null or p_attempt='00000000-0000-0000-0000-000000000000'::uuid or p_amount is null or p_amount='NaN'::numeric
 or p_amount<=0 or round(p_amount,2)<>p_amount or char_length(ref_value) not between 5 and 240 then raise exception 'Recebimento inválido' using errcode='22023';end if;
 select * into target from public.orders where id=p_order and store_id=p_store for update;
 if not found or target.gross<>p_amount or target.source is distinct from 'proprio' or target.receipt->>'payment' is distinct from 'dinheiro'
 or target.receipt->>'logistics' is distinct from 'retirada' then raise exception 'Pedido indisponível' using errcode='42501';end if;
 if not pitacco_private.staff_cash_pickup_eligible(target) and not exists(
 select 1 from public.manual_payments m where m.order_id=p_order and m.store_id=p_store and m.request_id=p_attempt
 and m.amount=p_amount and m.reference=public.dg_clean_text(ref_value))
 then raise exception 'Recebimento indisponível ou já registrado' using errcode='42501';end if;
 perform pitacco_private.staff_confirm_cash_core(p_order,p_attempt,p_amount,ref_value,p_store);
end $staff_cash$;
create or replace function public.pitacco_staff_courier_rename(p_store uuid,p_courier uuid,p_expected text,p_name text)
returns void language plpgsql security definer set search_path='' as $staff_courier_rename$
declare target public.couriers%rowtype; actor_id uuid:=auth.uid(); name_value text:=btrim(coalesce(p_name,''));
begin
 if actor_id is null then raise exception 'Sem permissão' using errcode='42501';end if;
 perform 1 from pitacco_private.staff_access_proposals p join pitacco_private.staff_access_bindings b on b.proposal_id=p.id
 where p.store_id=p_store and b.user_id=actor_id for share of p,b;
 if not coalesce(pitacco_private.staff_has_capability(p_store,'couriers.manage'),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 if char_length(name_value) not between 2 and 120 then raise exception 'Nome inválido' using errcode='22023';end if;
 select * into target from public.couriers where id=p_courier and store_id=p_store and fleet_type='propria' for update;
 if not found then raise exception 'Entregador indisponível' using errcode='42501';end if;
 if target.name is distinct from p_expected then raise exception 'Cadastro alterado; atualize a lista' using errcode='40001';end if;
 if target.name=name_value then return;end if;
 update public.couriers set name=name_value where id=p_courier and store_id=p_store and fleet_type='propria';
 insert into public.operation_audit(store_id,actor,action,details) values(p_store,actor_id,'staff_courier_renamed',jsonb_build_object('courier',p_courier,'from',target.name,'to',name_value));
end $staff_courier_rename$;
revoke all on function public.pitacco_staff_confirm_cash(uuid,uuid,uuid,numeric,text),public.pitacco_staff_courier_rename(uuid,uuid,text,text) from public,anon,authenticated;
grant execute on function public.pitacco_staff_confirm_cash(uuid,uuid,uuid,numeric,text),public.pitacco_staff_courier_rename(uuid,uuid,text,text) to authenticated;


-- Use the current merchant checkout, not client-supplied totals or a shadow
-- order table. Staff can initially create immediate, simple pickup orders only.
do $staff_create_install$
declare def text:=pg_get_functiondef('public.pitacco_merchant_create_checkout(uuid,uuid,text,text,text,text,jsonb,text,text,text,uuid,uuid)'::regprocedure);
 gate text:='auth.uid() is null or not public.is_store_manager(p_store)';
begin
 if strpos(def,'FUNCTION public.pitacco_merchant_create_checkout(')=0 or strpos(def,gate)=0 then raise exception 'Unexpected merchant checkout definition';end if;
 def:=replace(def,'FUNCTION public.pitacco_merchant_create_checkout(','FUNCTION pitacco_private.staff_checkout_core(');
 def:=replace(def,gate,$g$auth.uid() is null or not coalesce(pitacco_private.staff_has_capability(p_store,'orders.view'),false) or not coalesce(pitacco_private.staff_has_capability(p_store,'orders.create'),false)$g$);
 execute def;
end $staff_create_install$;
revoke all on function pitacco_private.staff_checkout_core(uuid,uuid,text,text,text,text,jsonb,text,text,text,uuid,uuid) from public,anon,authenticated,service_role;
create or replace function public.pitacco_staff_create_pickup(p_store uuid,p_request uuid,p_product uuid,p_quantity integer,p_customer text,p_phone text,p_notes text)
returns uuid language plpgsql security definer set search_path='' as $staff_create$
declare actor_id uuid:=auth.uid(); result jsonb; oid uuid; customer_value text:=btrim(coalesce(p_customer,'')); phone_value text:=pitacco_private.loyalty_normal_phone(p_phone); notes_value text:=btrim(coalesce(p_notes,'')); prior public.orders%rowtype; fingerprint text;
begin
 if actor_id is null then raise exception 'Sem permissão' using errcode='42501';end if;
 perform 1 from pitacco_private.staff_access_proposals p join pitacco_private.staff_access_bindings b on b.proposal_id=p.id
 where p.store_id=p_store and b.user_id=actor_id for share of p,b;
 if not coalesce(pitacco_private.staff_has_capability(p_store,'orders.view'),false)
 or not coalesce(pitacco_private.staff_has_capability(p_store,'orders.create'),false)
 then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_request is null or p_request='00000000-0000-0000-0000-000000000000'::uuid or p_product is null or p_quantity is null or p_quantity not between 1 and 20
 or char_length(customer_value) not between 2 and 120 or coalesce(phone_value,'') !~ '^[1-9][0-9](9[0-9]{8}|[2-9][0-9]{7})$' or char_length(notes_value)>240
 then raise exception 'Dados inválidos' using errcode='22023';end if;
 fingerprint:=encode(sha256(convert_to(jsonb_build_array(p_product,p_quantity,customer_value,phone_value,notes_value)::text,'UTF8')),'hex');
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_store::text||p_request::text,0));
 select * into prior from public.orders where store_id=p_store and request_id=p_request;
 if found then
  if exists(select 1 from public.operation_audit a where a.store_id=p_store and a.order_id=prior.id and a.actor=actor_id and a.action='staff_pickup_created' and a.details->>'fingerprint'=fingerprint)
  then return prior.id;end if;
  raise exception 'Solicitação já utilizada' using errcode='42501';
 end if;
 if not exists(select 1 from public.products p where p.id=p_product and p.store_id=p_store and p.menu_active
 and not exists(select 1 from public.product_option_groups g where g.store_id=p_store and g.product_id=p.id and g.enabled))
 then raise exception 'Produto indisponível ou exige configuração' using errcode='42501';end if;
 result:=pitacco_private.staff_checkout_core(p_store,p_request,'retirada',customer_value,phone_value,'',
 jsonb_build_array(jsonb_build_object('product_id',p_product,'quantity',p_quantity,'options','[]'::jsonb)),'dinheiro',notes_value,'',null,null);
 if result?'error' then raise exception 'Não foi possível registrar o pedido';end if;
 oid:=(result->>'order_id')::uuid;
 if oid is null or not exists(select 1 from public.orders where id=oid and store_id=p_store and request_id=p_request and source='proprio') then raise exception 'Pedido não confirmado';end if;
 insert into public.operation_audit(store_id,order_id,actor,action,details) values(p_store,oid,actor_id,'staff_pickup_created',jsonb_build_object('fingerprint',fingerprint));
 return oid;
end $staff_create$;
-- Pause/resume only, preserving the weekly schedule and appointment setting.
-- Lock in the same order as the existing opening-hours editor and checkout.
create or replace function public.pitacco_staff_pause_store(p_store uuid,p_expected integer,p_paused boolean)
returns void language plpgsql security definer set search_path='' as $staff_pause$
declare actor_id uuid:=auth.uid(); target public.pitacco_store_hours%rowtype;
begin
 if actor_id is null or p_expected is null or p_paused is null then raise exception 'Sem permissão' using errcode='42501';end if;
 perform 1 from pitacco_private.staff_access_proposals p join pitacco_private.staff_access_bindings b on b.proposal_id=p.id
 where p.store_id=p_store and b.user_id=actor_id for share of p,b;
 if not coalesce(pitacco_private.staff_has_capability(p_store,'store.settings'),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 perform 1 from public.public_menu_settings where store_id=p_store for update;
 select * into target from public.pitacco_store_hours where store_id=p_store for update;
 if not found or target.revision is distinct from p_expected then raise exception 'Configuração alterada; atualize a tela' using errcode='40001';end if;
 if target.paused=p_paused then return;end if;
 update public.pitacco_store_hours set paused=p_paused,revision=revision+1,updated_at=now() where store_id=p_store;
 insert into public.operation_audit(store_id,actor,action,details) values(p_store,actor_id,'staff_store_pause_changed',jsonb_build_object('from',target.paused,'to',p_paused));
end $staff_pause$;
revoke all on function public.pitacco_staff_create_pickup(uuid,uuid,uuid,integer,text,text,text),public.pitacco_staff_pause_store(uuid,integer,boolean) from public,anon,authenticated;
grant execute on function public.pitacco_staff_create_pickup(uuid,uuid,uuid,integer,text,text,text),public.pitacco_staff_pause_store(uuid,integer,boolean) to authenticated;


create or replace function public.pitacco_staff_save_customer_note(p_store uuid,p_phone text,p_expected integer,p_note text)
returns void language plpgsql security definer set search_path='' as $staff_note$
declare actor_id uuid:=auth.uid(); note_value text:=btrim(coalesce(p_note,'')); target pitacco_private.staff_customer_notes%rowtype;
begin
 if actor_id is null then raise exception 'Sem permissão' using errcode='42501';end if;
 perform 1 from pitacco_private.staff_access_proposals p join pitacco_private.staff_access_bindings b on b.proposal_id=p.id
 where p.store_id=p_store and b.user_id=actor_id for share of p,b;
 if not coalesce(pitacco_private.staff_has_capability(p_store,'customers.view'),false)
 or not coalesce(pitacco_private.staff_has_capability(p_store,'customers.manage'),false)
 then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_phone is null or p_phone !~ '^[0-9]{10,11}$' or p_expected is null or p_expected<0 or char_length(note_value)>240
 then raise exception 'Observação inválida' using errcode='22023';end if;
 if not exists(select 1 from pitacco_private.merchant_customer_order_rows(p_store) where phone=p_phone)
 and not exists(select 1 from public.pitacco_v2_customer_profiles where store_id=p_store and phone=p_phone)
 then raise exception 'Cliente indisponível' using errcode='42501';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_store::text||':'||p_phone,82912));
 select * into target from pitacco_private.staff_customer_notes where store_id=p_store and phone=p_phone for update;
 if coalesce(target.revision,0)<>p_expected then raise exception 'Observação alterada; atualize a lista' using errcode='40001';end if;
 if coalesce(target.note,'')=note_value then return;end if;
 insert into pitacco_private.staff_customer_notes(store_id,phone,note,revision,updated_by) values(p_store,p_phone,note_value,p_expected+1,actor_id)
 on conflict(store_id,phone) do update set note=excluded.note,revision=excluded.revision,updated_by=excluded.updated_by,updated_at=now();
 insert into public.operation_audit(store_id,actor,action,details) values(p_store,actor_id,'staff_customer_note_changed',jsonb_build_object('revision',p_expected+1));
end $staff_note$;
-- The store manager can review the same annotations without receiving a staff role.
create or replace function public.pitacco_manager_customer_note(p_store uuid,p_phone text)
returns jsonb language plpgsql stable security definer set search_path='' as $manager_note$
declare result jsonb;
begin
 if auth.uid() is null or not coalesce(public.is_store_manager(p_store),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 select jsonb_build_object('note',n.note,'revision',n.revision,'updated_at',n.updated_at) into result from pitacco_private.staff_customer_notes n where n.store_id=p_store and n.phone=p_phone;
 return coalesce(result,'{"note":"","revision":0}'::jsonb);
end $manager_note$;
-- Suspension only: do not reactivate, create, increase discounts or alter
-- a reward, campaign, customer-specific coupon, balance or ledger.
create or replace function public.pitacco_staff_suspend_coupon(p_store uuid,p_coupon uuid)
returns void language plpgsql security definer set search_path='' as $staff_coupon$
declare actor_id uuid:=auth.uid(); target public.loyalty_coupons%rowtype;
begin
 if actor_id is null then raise exception 'Sem permissão' using errcode='42501';end if;
 perform 1 from pitacco_private.staff_access_proposals p join pitacco_private.staff_access_bindings b on b.proposal_id=p.id
 where p.store_id=p_store and b.user_id=actor_id for share of p,b;
 if not coalesce(pitacco_private.staff_has_capability(p_store,'loyalty.manage'),false) or not pitacco_private.loyalty_available(p_store)
 then raise exception 'Sem permissão' using errcode='42501';end if;
 perform 1 from public.public_menu_settings where store_id=p_store for update;
 select * into target from public.loyalty_coupons where id=p_coupon and store_id=p_store and kind='coupon' and target_customer_id is null and reward_request_id is null for update;
 if not found then raise exception 'Cupom indisponível' using errcode='42501';end if;
 if not target.active then return;end if;
 update public.loyalty_coupons set active=false where id=p_coupon and store_id=p_store;
 insert into public.operation_audit(store_id,actor,action,details) values(p_store,actor_id,'staff_coupon_suspended',jsonb_build_object('coupon',p_coupon));
end $staff_coupon$;
revoke all on function public.pitacco_staff_save_customer_note(uuid,text,integer,text),public.pitacco_manager_customer_note(uuid,text),public.pitacco_staff_suspend_coupon(uuid,uuid) from public,anon,authenticated;
grant execute on function public.pitacco_staff_save_customer_note(uuid,text,integer,text),public.pitacco_manager_customer_note(uuid,text),public.pitacco_staff_suspend_coupon(uuid,uuid) to authenticated;


create or replace function public.pitacco_staff_withdraw_ifood_request(p_store uuid,p_request uuid)
returns void language plpgsql security definer set search_path='' as $staff_ifood_withdraw$
declare actor_id uuid:=auth.uid();
begin
 if actor_id is null then raise exception 'Sem permissão' using errcode='42501';end if;
 perform 1 from pitacco_private.staff_access_proposals p join pitacco_private.staff_access_bindings b on b.proposal_id=p.id
 where p.store_id=p_store and b.user_id=actor_id for share of p,b;
 if not coalesce(pitacco_private.staff_has_capability(p_store,'integrations.manage'),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 -- Only unreviewed requests. Do not touch active connections or awaiting
 -- requests already queued for provider verification.
 update pitacco_private.ifood_central_requests set state='rejected',updated_at=now()
 where id=p_request and store_id=p_store and state='pending' and reviewed_by is null;
 if not found then raise exception 'Solicitação indisponível ou já analisada' using errcode='42501';end if;
 insert into public.operation_audit(store_id,actor,action,details) values(p_store,actor_id,'staff_ifood_request_withdrawn',jsonb_build_object('request',p_request));
end $staff_ifood_withdraw$;
create or replace function public.pitacco_staff_revoke_operational(p_store uuid,p_proposal uuid,p_revision bigint)
returns void language plpgsql security definer set search_path='' as $staff_operational_revoke$
declare actor_id uuid:=auth.uid(); target pitacco_private.staff_access_proposals%rowtype; target_user uuid;
begin
 if actor_id is null or p_revision is null or p_proposal is null then raise exception 'Sem permissão' using errcode='42501';end if;
 -- Serialize proposal mutation, and lock actor plus target in deterministic order.
 perform 1 from pitacco_private.staff_access_proposals p where p.store_id=p_store and
 (p.id=p_proposal or exists(select 1 from pitacco_private.staff_access_bindings b where b.proposal_id=p.id and b.user_id=actor_id))
 order by p.id for update;
 perform 1 from pitacco_private.staff_access_bindings b join pitacco_private.staff_access_proposals p on p.id=b.proposal_id
 where p.store_id=p_store and (p.id=p_proposal or b.user_id=actor_id) order by b.proposal_id for update of b;
 if not coalesce(pitacco_private.staff_has_capability(p_store,'staff.manage'),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 select * into target from pitacco_private.staff_access_proposals where id=p_proposal and store_id=p_store and status='pending' and revision=p_revision;
 if not found or not pitacco_private.staff_operational_revoke_allowed(target.permissions) then raise exception 'Perfil protegido ou indisponível' using errcode='42501';end if;
 select user_id into target_user from pitacco_private.staff_access_bindings where proposal_id=target.id and proposal_revision=target.revision;
 if target_user is null or target_user=actor_id or not pitacco_private.staff_is_isolated(target_user) then raise exception 'Perfil protegido ou indisponível' using errcode='42501';end if;
 update pitacco_private.staff_access_proposals set status='cancelled',revision=revision+1,updated_by=actor_id,updated_at=now() where id=target.id;
 delete from pitacco_private.staff_access_bindings where proposal_id=target.id;
 -- Revision invalidates any existing invite; restricted identity marker remains.
 insert into pitacco_private.staff_access_proposal_audit(store_id,proposal_id,actor_id,action,revision,permissions)
 values(p_store,target.id,actor_id,'cancelled',target.revision+1,target.permissions);
 insert into pitacco_private.staff_binding_audit(proposal_id,store_id,user_id,actor_id,action)
 values(target.id,p_store,target_user,actor_id,'revoked');
end $staff_operational_revoke$;
revoke all on function public.pitacco_staff_withdraw_ifood_request(uuid,uuid),public.pitacco_staff_revoke_operational(uuid,uuid,bigint) from public,anon,authenticated;
grant execute on function public.pitacco_staff_withdraw_ifood_request(uuid,uuid),public.pitacco_staff_revoke_operational(uuid,uuid,bigint) to authenticated;


-- Multi-product pickup: server-side price and availability, no client totals.
-- Keep existing single-product RPC for compatibility during staging.
create or replace function public.pitacco_staff_create_pickup_cart(p_store uuid,p_request uuid,p_items jsonb,p_customer text,p_phone text,p_notes text)
returns uuid language plpgsql security definer set search_path='' as $staff_cart$
declare actor_id uuid:=auth.uid(); result jsonb; oid uuid; customer_value text:=btrim(coalesce(p_customer,'')); phone_value text:=pitacco_private.loyalty_normal_phone(p_phone); notes_value text:=btrim(coalesce(p_notes,'')); prior public.orders%rowtype; fingerprint text; entry jsonb; pid uuid; qty integer; item_count integer; total_qty integer:=0; normalized jsonb:='[]'::jsonb;
begin
 if actor_id is null then raise exception 'Sem permissão' using errcode='42501';end if;
 perform 1 from pitacco_private.staff_access_proposals p join pitacco_private.staff_access_bindings b on b.proposal_id=p.id
 where p.store_id=p_store and b.user_id=actor_id for share of p,b;
 if not coalesce(pitacco_private.staff_has_capability(p_store,'orders.view'),false)
 or not coalesce(pitacco_private.staff_has_capability(p_store,'orders.create'),false)
 then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_request is null or p_request='00000000-0000-0000-0000-000000000000'::uuid
 or char_length(customer_value) not between 2 and 120 or coalesce(phone_value,'') !~ '^[1-9][0-9](9[0-9]{8}|[2-9][0-9]{7})$'
 or char_length(notes_value)>240 or jsonb_typeof(p_items) is distinct from 'array'
 then raise exception 'Dados inválidos' using errcode='22023';end if;
 item_count:=jsonb_array_length(p_items);
 if item_count not between 1 and 20 then raise exception 'Quantidade de produtos inválida' using errcode='22023';end if;
 for entry in select value from jsonb_array_elements(p_items) loop
  if jsonb_typeof(entry) is distinct from 'object' then raise exception 'Item inválido' using errcode='22023';end if;
  if (entry-'product_id'-'quantity')<>'{}'::jsonb or jsonb_typeof(entry->'product_id') is distinct from 'string'
  or coalesce(entry->>'product_id','') !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
  or jsonb_typeof(entry->'quantity') is distinct from 'number' or coalesce(entry->>'quantity','') !~ '^[0-9]{1,2}$'
  then raise exception 'Item inválido' using errcode='22023';end if;
  pid:=(entry->>'product_id')::uuid; qty:=(entry->>'quantity')::integer;
  if qty not between 1 and 20 or exists(select 1 from jsonb_array_elements(normalized) e where (e->>'product_id')::uuid=pid)
  then raise exception 'Quantidade inválida ou produto repetido' using errcode='22023';end if;
  total_qty:=total_qty+qty;
  normalized:=normalized||jsonb_build_array(jsonb_build_object('product_id',pid,'quantity',qty,'options','[]'::jsonb));
 end loop;
 if total_qty>100 then raise exception 'Limite de unidades excedido' using errcode='22023';end if;
 select jsonb_agg(e order by e->>'product_id') into normalized from jsonb_array_elements(normalized) e;
 fingerprint:=encode(sha256(convert_to(jsonb_build_array(normalized,customer_value,phone_value,notes_value)::text,'UTF8')),'hex');
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_store::text||p_request::text,0));
 select * into prior from public.orders where store_id=p_store and request_id=p_request;
 if found then
  if exists(select 1 from public.operation_audit a where a.store_id=p_store and a.order_id=prior.id and a.actor=actor_id and a.action='staff_pickup_cart_created' and a.details->>'fingerprint'=fingerprint)
  then return prior.id;end if;
  raise exception 'Solicitação já utilizada' using errcode='42501';
 end if;
 if exists(select 1 from jsonb_array_elements(normalized) e where not exists(
  select 1 from public.products p where p.id=(e->>'product_id')::uuid and p.store_id=p_store and p.menu_active
  and not exists(select 1 from public.product_option_groups g where g.store_id=p_store and g.product_id=p.id and g.enabled)))
 then raise exception 'Produto indisponível ou exige configuração' using errcode='42501';end if;
 result:=pitacco_private.staff_checkout_core(p_store,p_request,'retirada',customer_value,phone_value,'',normalized,'dinheiro',notes_value,'',null,null);
 if result?'error' then raise exception 'Não foi possível registrar o pedido';end if;
 oid:=(result->>'order_id')::uuid;
 if oid is null or not exists(select 1 from public.orders where id=oid and store_id=p_store and request_id=p_request and source='proprio') then raise exception 'Pedido não confirmado';end if;
 insert into public.operation_audit(store_id,order_id,actor,action,details) values(p_store,oid,actor_id,'staff_pickup_cart_created',jsonb_build_object('fingerprint',fingerprint,'items',item_count,'units',total_qty));
 return oid;
end $staff_cart$;
revoke all on function public.pitacco_staff_create_pickup_cart(uuid,uuid,jsonb,text,text,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_staff_create_pickup_cart(uuid,uuid,jsonb,text,text,text) to authenticated;

notify pgrst,'reload schema';
commit;
