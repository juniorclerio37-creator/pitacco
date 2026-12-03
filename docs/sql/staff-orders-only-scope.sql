-- Final operational scope overlay. Staging only; apply AFTER all three staff scripts.

begin;

create or replace function pitacco_private.staff_proposed_permission_ids()
returns text[] language sql immutable set search_path='' as $catalog$
 select array['orders.view','orders.create','orders.accept','orders.prepare','orders.cancel','orders.history','orders.reprint','delivery.view','delivery.assign','delivery.manage','cash.manage']::text[]
$catalog$;

create or replace function pitacco_private.staff_operational_permissions_valid(p text[])
returns boolean language sql immutable set search_path='' as $valid$
 select coalesce(cardinality(p)>0 and cardinality(p)<=11 and array_position(p,null) is null
 and p<@pitacco_private.staff_proposed_permission_ids()
 and (not (p && array['orders.accept','orders.prepare','orders.cancel','orders.history','orders.reprint']::text[]) or 'orders.view'=any(p))
 and (not (p && array['delivery.assign','delivery.manage']::text[]) or 'delivery.view'=any(p)),false)
$valid$;
revoke all on function pitacco_private.staff_operational_permissions_valid(text[]) from public,anon,authenticated,service_role;

create or replace function public.pitacco_save_staff_access_proposal(p_store uuid,p_email text,p_name text,p_permissions text[],p_revision bigint default 0)
returns jsonb language plpgsql security definer set search_path='' as $save$
declare actor uuid:=auth.uid(); email_value text:=lower(btrim(p_email)); name_value text:=btrim(p_name); current_row pitacco_private.staff_access_proposals%rowtype; saved pitacco_private.staff_access_proposals%rowtype; normalized text[]; event_action text;
begin
 if actor is null or not public.is_store_manager(p_store) then raise exception 'Sem permissão' using errcode='42501';end if;
 if email_value is null or email_value !~ '^[^[:space:]@]+@[^[:space:]@]+[.][^[:space:]@]+$' or length(email_value)>320 or name_value is null or length(name_value) not between 1 and 120 then raise exception 'Nome ou e-mail inválido' using errcode='22023';end if;
 if p_permissions is null or cardinality(p_permissions)>64 or exists(select 1 from unnest(p_permissions) v where v is null or not(v=any(pitacco_private.staff_proposed_permission_ids()))) then raise exception 'Permissão inválida' using errcode='22023';end if;
 select coalesce(array_agg(distinct v order by v),'{}'::text[]) into normalized from unnest(p_permissions) v;
 if 'orders.accept'=any(normalized) and not (array['orders.view']::text[]<@normalized) then raise exception 'Permissão de visualização obrigatória' using errcode='22023';end if;
 if 'orders.prepare'=any(normalized) and not (array['orders.view']::text[]<@normalized) then raise exception 'Permissão de visualização obrigatória' using errcode='22023';end if;
 if 'orders.cancel'=any(normalized) and not (array['orders.view']::text[]<@normalized) then raise exception 'Permissão de visualização obrigatória' using errcode='22023';end if;
 if 'orders.history'=any(normalized) and not (array['orders.view']::text[]<@normalized) then raise exception 'Permissão de visualização obrigatória' using errcode='22023';end if;
 if 'orders.reprint'=any(normalized) and not (array['orders.view']::text[]<@normalized) then raise exception 'Permissão de visualização obrigatória' using errcode='22023';end if;
 if not pitacco_private.staff_operational_permissions_valid(normalized) then raise exception 'Permissões operacionais inválidas' using errcode='22023';end if;
 if 'delivery.assign'=any(normalized) and not (array['delivery.view']::text[]<@normalized) then raise exception 'Permissão de visualização obrigatória' using errcode='22023';end if;
 if 'delivery.manage'=any(normalized) and not (array['delivery.view']::text[]<@normalized) then raise exception 'Permissão de visualização obrigatória' using errcode='22023';end if;
 if 'catalog.manage'=any(normalized) and not (array['catalog.view']::text[]<@normalized) then raise exception 'Permissão de visualização obrigatória' using errcode='22023';end if;
 if 'inventory.manage'=any(normalized) and not (array['inventory.view']::text[]<@normalized) then raise exception 'Permissão de visualização obrigatória' using errcode='22023';end if;
 if 'customers.manage'=any(normalized) and not (array['customers.view']::text[]<@normalized) then raise exception 'Permissão de visualização obrigatória' using errcode='22023';end if;
 if 'finance.manage'=any(normalized) and not (array['finance.view']::text[]<@normalized) then raise exception 'Permissão de visualização obrigatória' using errcode='22023';end if;
 perform 1 from public.stores where id=p_store for update;
 if not found then raise exception 'Loja não encontrada';end if;
 select * into current_row from pitacco_private.staff_access_proposals where store_id=p_store and email=email_value for update;
 if found then
  if p_revision is distinct from current_row.revision then raise exception 'Registro alterado. Atualize a lista.' using errcode='40001';end if;
  update pitacco_private.staff_access_proposals set display_name=name_value,permissions=normalized,status='pending',revision=revision+1,updated_by=actor,updated_at=now() where id=current_row.id returning * into saved;
  event_action:='updated';
 else
  if p_revision is distinct from 0::bigint then raise exception 'Registro alterado. Atualize a lista.' using errcode='40001';end if;
  insert into pitacco_private.staff_access_proposals(store_id,email,display_name,permissions,created_by,updated_by) values(p_store,email_value,name_value,normalized,actor,actor) returning * into saved;
  event_action:='created';
 end if;
 insert into pitacco_private.staff_access_proposal_audit(store_id,proposal_id,actor_id,action,revision,permissions) values(p_store,saved.id,actor,event_action,saved.revision,saved.permissions);
 return jsonb_build_object('id',saved.id,'revision',saved.revision,'status',saved.status);
end $save$;

create or replace function pitacco_private.staff_has_capability(p_store uuid,p_capability text)
returns boolean language sql stable security definer set search_path='' as $allowed$
 select auth.uid() is not null and p_capability=any(pitacco_private.staff_proposed_permission_ids())
 and pitacco_private.staff_is_isolated(auth.uid())
 and exists(
 select 1 from pitacco_private.staff_access_bindings b
 join pitacco_private.staff_access_proposals p on p.id=b.proposal_id and p.revision=b.proposal_revision
 join auth.users u on u.id=b.user_id and lower(btrim(u.email))=p.email
 join auth.sessions s on s.user_id=u.id and s.id::text=auth.jwt()->>'session_id' and (s.not_after is null or s.not_after>now())
 where b.user_id=auth.uid() and p.store_id=p_store and p.status='pending'
 and pitacco_private.staff_operational_permissions_valid(p.permissions) and p_capability=any(p.permissions) and u.email_confirmed_at is not null
 and (u.banned_until is null or u.banned_until<=now()))
$allowed$;

create or replace function public.pitacco_staff_workspaces()
returns jsonb language sql stable security definer set search_path='' as $workspaces$
 select coalesce(jsonb_agg(jsonb_build_object('store_id',p.store_id,'store_name',s.name,'permissions',p.permissions) order by s.name,p.store_id),'[]'::jsonb)
 from pitacco_private.staff_access_bindings b
 join pitacco_private.staff_access_proposals p on p.id=b.proposal_id and p.revision=b.proposal_revision
 join public.stores s on s.id=p.store_id
 where b.user_id=auth.uid() and pitacco_private.staff_operational_permissions_valid(p.permissions) and exists(select 1 from unnest(p.permissions) permission where pitacco_private.staff_has_capability(p.store_id,permission))
$workspaces$;

create or replace function public.pitacco_bind_staff_kitchen(p_store uuid,p_proposal uuid,p_revision bigint)
returns void language plpgsql security definer set search_path='' as $bind$
declare actor uuid:=auth.uid(); profile_row pitacco_private.staff_access_proposals%rowtype; target uuid;
begin
 if actor is null or not public.is_store_manager(p_store) then raise exception 'Sem permissão' using errcode='42501';end if;
 select * into profile_row from pitacco_private.staff_access_proposals
 where id=p_proposal and store_id=p_store and revision=p_revision and status='pending' for update;
 if not found then raise exception 'Perfil indisponível ou alterado' using errcode='40001';end if;
 -- Fail closed until each additional capability has a verified server implementation.
 if not pitacco_private.staff_operational_permissions_valid(profile_row.permissions) then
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

create or replace function public.pitacco_issue_staff_invite(p_store uuid,p_proposal uuid,p_revision bigint)
returns jsonb language plpgsql security definer set search_path='' as $issue$
declare actor uuid:=auth.uid(); p pitacco_private.staff_access_proposals%rowtype; token text; expiry timestamptz:=now()+interval '48 hours';
begin
 if actor is null or not public.is_store_manager(p_store)
 or not exists(select 1 from public.store_members m where m.store_id=p_store and m.user_id=actor and m.role='gestor')
 then raise exception 'Sem permissão' using errcode='42501';end if;
 select * into p from pitacco_private.staff_access_proposals
 where id=p_proposal and store_id=p_store and revision=p_revision and status='pending' for update;
 if not found then raise exception 'Perfil alterado ou indisponível' using errcode='40001';end if;
 if not pitacco_private.staff_operational_permissions_valid(p.permissions)
 then raise exception 'Permissões ainda não homologadas para convite' using errcode='22023';end if;
 if exists(select 1 from pitacco_private.staff_access_bindings b where b.proposal_id=p.id and b.proposal_revision=p.revision)
 then raise exception 'Este perfil já possui vínculo ativo';end if;
 token:=encode(extensions.gen_random_bytes(24),'hex');
 insert into pitacco_private.staff_invitations(proposal_id,proposal_revision,token_hash,issued_by,expires_at)
 values(p.id,p.revision,pg_catalog.sha256(pg_catalog.convert_to(token,'UTF8')),actor,expiry)
 on conflict(proposal_id) do update set proposal_revision=excluded.proposal_revision,token_hash=excluded.token_hash,
 issued_by=excluded.issued_by,issued_at=now(),expires_at=excluded.expires_at,claimed_at=null,claimed_by=null;
 insert into pitacco_private.staff_access_proposal_audit(store_id,proposal_id,actor_id,action,revision,permissions)
 values(p_store,p.id,actor,'updated',p.revision,p.permissions);
 return jsonb_build_object('code',token,'expires_at',expiry);
end $issue$;

create or replace function public.pitacco_claim_staff_invite(p_code text)
returns jsonb language plpgsql security definer set search_path='' as $claim$
declare actor uuid:=auth.uid(); email_value text; h bytea; target uuid; p pitacco_private.staff_access_proposals%rowtype; i pitacco_private.staff_invitations%rowtype;
begin
 if actor is null or p_code is null or p_code!~'^[a-f0-9]{48}$' then raise exception 'Convite inválido ou indisponível' using errcode='42501';end if;
 select lower(btrim(u.email)) into email_value from auth.users u join auth.sessions s on s.user_id=u.id
 where u.id=actor and u.email_confirmed_at is not null and s.id::text=auth.jwt()->>'session_id' and (s.not_after is null or s.not_after>now())
 and (u.banned_until is null or u.banned_until<=now());
 if email_value is null or not pitacco_private.staff_is_isolated(actor)
 then raise exception 'Convite inválido ou indisponível' using errcode='42501';end if;
 h:=pg_catalog.sha256(pg_catalog.convert_to(p_code,'UTF8'));
 select proposal_id into target from pitacco_private.staff_invitations where token_hash=h;
 if target is null then raise exception 'Convite inválido ou indisponível' using errcode='42501';end if;
 -- Match the lock order used by issuing, editing, and revoking a profile.
 select * into p from pitacco_private.staff_access_proposals where id=target for update;
 if not found then raise exception 'Convite inválido ou indisponível' using errcode='42501';end if;
 select * into i from pitacco_private.staff_invitations where proposal_id=target and token_hash=h for update;
 if not found or i.claimed_at is not null or i.expires_at<=now() or i.proposal_revision<>p.revision
 or p.status<>'pending' or p.email<>email_value or not pitacco_private.staff_operational_permissions_valid(p.permissions)
 or not exists(select 1 from public.store_members m where m.store_id=p.store_id and m.user_id=i.issued_by and m.role='gestor')
 then raise exception 'Convite inválido ou indisponível' using errcode='42501';end if;
 insert into pitacco_private.staff_restricted_identities(user_id) values(actor) on conflict do nothing;
 insert into pitacco_private.staff_access_bindings(proposal_id,user_id,proposal_revision,bound_by)
 values(p.id,actor,p.revision,i.issued_by)
 on conflict(proposal_id) do update set user_id=excluded.user_id,proposal_revision=excluded.proposal_revision,bound_by=excluded.bound_by,bound_at=now();
 update pitacco_private.staff_invitations set claimed_at=now(),claimed_by=actor where proposal_id=p.id;
 insert into pitacco_private.staff_binding_audit(proposal_id,store_id,user_id,actor_id,action)
 values(p.id,p.store_id,actor,i.issued_by,'bound');
 return jsonb_build_object('store_id',p.store_id,'status','claimed');
end $claim$;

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

  select coalesce(jsonb_agg(jsonb_build_object('id',o.id,'number',left(coalesce(nullif(o.receipt->>'display_number',''),o.id::text),80),'amount',o.gross) order by o.created_at desc,o.id),'[]'::jsonb) into result
  from (select x.* from public.orders x where x.store_id=p_store and pitacco_private.staff_cash_pickup_eligible(x)
  order by x.created_at desc,x.id limit 50 offset p_offset) o;
 when 'couriers.manage' then
  select coalesce(jsonb_agg(jsonb_build_object('id',c.id,'name',c.name,'active',c.active,'available',c.available) order by c.name,c.id),'[]'::jsonb) into result
  from (select id,name,active,available from public.couriers where store_id=p_store and fleet_type='propria' order by name,id limit 50 offset p_offset) c;

 when 'orders.create' then
  -- The module gate above checks orders.create without exposing order lists.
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

create or replace function public.pitacco_staff_confirm_cash(p_store uuid,p_order uuid,p_attempt uuid,p_amount numeric,p_reference text)
returns void language plpgsql security definer set search_path='' as $staff_cash$
declare target public.orders%rowtype; actor_id uuid:=auth.uid(); ref_value text:=btrim(coalesce(p_reference,''));
begin
 if actor_id is null then raise exception 'Sem permissão' using errcode='42501';end if;
 perform 1 from pitacco_private.staff_access_proposals p join pitacco_private.staff_access_bindings b on b.proposal_id=p.id
 where p.store_id=p_store and b.user_id=actor_id for share of p,b;
 if not coalesce(pitacco_private.staff_has_capability(p_store,'cash.manage'),false)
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

do $cash_scope$
declare d text:=pg_get_functiondef('pitacco_private.staff_confirm_cash_core(uuid,uuid,numeric,text,uuid)'::regprocedure);
 a text:=$a$not coalesce(pitacco_private.staff_has_capability(p_store,'cash.view'),false) or $a$;
begin
 if strpos(d,a)=0 then raise exception 'Unexpected cash authorization';end if;
 execute replace(d,a,'');
end $cash_scope$;

notify pgrst,'reload schema';

commit;

