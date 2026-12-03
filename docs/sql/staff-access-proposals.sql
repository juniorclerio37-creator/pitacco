-- Review/staging only. This does not grant membership, create auth accounts or activate employees.
-- Keep current roles and policies unchanged until all module-specific enforcement is verified.
begin;
create table if not exists pitacco_private.staff_access_proposals(
 id uuid primary key default gen_random_uuid(),
 store_id uuid not null references public.stores(id) on delete cascade,
 email text not null check(email=lower(btrim(email)) and length(email) between 3 and 320),
 display_name text not null check(length(btrim(display_name)) between 1 and 120),
 permissions text[] not null default '{}',
 status text not null default 'pending' check(status in ('pending','cancelled')),
 revision bigint not null default 1,
 created_by uuid not null,
 updated_by uuid not null,
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 unique(store_id,email)
);
alter table pitacco_private.staff_access_proposals enable row level security;
revoke all on pitacco_private.staff_access_proposals from public,anon,authenticated;
create table if not exists pitacco_private.staff_access_proposal_audit(
 id uuid primary key default gen_random_uuid(),
 store_id uuid not null references public.stores(id) on delete cascade,
 proposal_id uuid not null references pitacco_private.staff_access_proposals(id) on delete cascade,
 actor_id uuid not null,
 action text not null check(action in ('created','updated','cancelled')),
 revision bigint not null,
 permissions text[] not null,
 created_at timestamptz not null default now()
);
alter table pitacco_private.staff_access_proposal_audit enable row level security;
revoke all on pitacco_private.staff_access_proposal_audit from public,anon,authenticated;

create or replace function pitacco_private.staff_proposed_permission_ids()
returns text[] language sql immutable set search_path='' as $catalog$
 select array['orders.view','orders.create','orders.accept','orders.prepare','orders.cancel','orders.history','orders.reprint','cash.view','cash.manage','delivery.view','delivery.assign','delivery.manage','couriers.manage','catalog.view','catalog.manage','inventory.view','inventory.manage','customers.view','customers.manage','loyalty.manage','finance.view','finance.manage','reports.view','store.settings','integrations.manage','staff.manage']::text[]
$catalog$;
revoke all on function pitacco_private.staff_proposed_permission_ids() from public,anon,authenticated;
create or replace function public.pitacco_list_staff_access_proposals(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $list$
begin
 if auth.uid() is null or not public.is_store_manager(p_store) then raise exception 'Sem permissão' using errcode='42501';end if;
 return coalesce((select jsonb_agg(jsonb_build_object('id',p.id,'email',p.email,'display_name',p.display_name,'permissions',p.permissions,'status',p.status,'revision',p.revision) order by p.display_name,p.email)
 from pitacco_private.staff_access_proposals p where p.store_id=p_store),'[]'::jsonb);
end $list$;
create or replace function public.pitacco_save_staff_access_proposal(p_store uuid,p_email text,p_name text,p_permissions text[],p_revision bigint default 0)
returns jsonb language plpgsql security definer set search_path='' as $save$
declare actor uuid:=auth.uid(); email_value text:=lower(btrim(p_email)); name_value text:=btrim(p_name); current_row pitacco_private.staff_access_proposals%rowtype; saved pitacco_private.staff_access_proposals%rowtype; normalized text[]; event_action text;
begin
 if actor is null or not public.is_store_manager(p_store) then raise exception 'Sem permissão' using errcode='42501';end if;
 if email_value is null or email_value !~ '^[^[:space:]@]+@[^[:space:]@]+[.][^[:space:]@]+$' or length(email_value)>320 or name_value is null or length(name_value) not between 1 and 120 then raise exception 'Nome ou e-mail inválido' using errcode='22023';end if;
 if p_permissions is null or cardinality(p_permissions)>64 or exists(select 1 from unnest(p_permissions) v where v is null or not(v=any(pitacco_private.staff_proposed_permission_ids()))) then raise exception 'Permissão inválida' using errcode='22023';end if;
 select coalesce(array_agg(distinct v order by v),'{}'::text[]) into normalized from unnest(p_permissions) v;
 if 'orders.create'=any(normalized) and not (array['orders.view']::text[]<@normalized) then raise exception 'Permissão de visualização obrigatória' using errcode='22023';end if;
 if 'orders.accept'=any(normalized) and not (array['orders.view']::text[]<@normalized) then raise exception 'Permissão de visualização obrigatória' using errcode='22023';end if;
 if 'orders.prepare'=any(normalized) and not (array['orders.view']::text[]<@normalized) then raise exception 'Permissão de visualização obrigatória' using errcode='22023';end if;
 if 'orders.cancel'=any(normalized) and not (array['orders.view']::text[]<@normalized) then raise exception 'Permissão de visualização obrigatória' using errcode='22023';end if;
 if 'orders.history'=any(normalized) and not (array['orders.view']::text[]<@normalized) then raise exception 'Permissão de visualização obrigatória' using errcode='22023';end if;
 if 'orders.reprint'=any(normalized) and not (array['orders.view']::text[]<@normalized) then raise exception 'Permissão de visualização obrigatória' using errcode='22023';end if;
 if 'cash.manage'=any(normalized) and not (array['cash.view']::text[]<@normalized) then raise exception 'Permissão de visualização obrigatória' using errcode='22023';end if;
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
create or replace function public.pitacco_cancel_staff_access_proposal(p_store uuid,p_id uuid,p_revision bigint)
returns void language plpgsql security definer set search_path='' as $cancel$
declare actor uuid:=auth.uid(); saved pitacco_private.staff_access_proposals%rowtype;
begin
 if actor is null or not public.is_store_manager(p_store) then raise exception 'Sem permissão' using errcode='42501';end if;
 update pitacco_private.staff_access_proposals set status='cancelled',revision=revision+1,updated_by=actor,updated_at=now()
 where store_id=p_store and id=p_id and revision=p_revision and status='pending' returning * into saved;
 if not found then raise exception 'Registro indisponível ou alterado. Atualize a lista.' using errcode='40001';end if;
 insert into pitacco_private.staff_access_proposal_audit(store_id,proposal_id,actor_id,action,revision,permissions) values(p_store,saved.id,actor,'cancelled',saved.revision,saved.permissions);
end $cancel$;
revoke all on function public.pitacco_list_staff_access_proposals(uuid),public.pitacco_save_staff_access_proposal(uuid,text,text,text[],bigint),public.pitacco_cancel_staff_access_proposal(uuid,uuid,bigint) from public,anon,authenticated;
grant execute on function public.pitacco_list_staff_access_proposals(uuid),public.pitacco_save_staff_access_proposal(uuid,text,text,text[],bigint),public.pitacco_cancel_staff_access_proposal(uuid,uuid,bigint) to authenticated;
notify pgrst,'reload schema';
commit;
