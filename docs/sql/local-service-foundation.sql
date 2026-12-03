-- Shared local service foundations. Staging only; no sale/receipt is created by opening a tab.
begin;
create table pitacco_private.local_service_settings(
 store_id uuid primary key references public.stores(id) on delete cascade,
 enabled boolean not null default false,
 allow_standalone boolean not null default false,
 revision bigint not null default 0,
 updated_at timestamptz not null default now()
);
create table pitacco_private.local_service_tables(
 id uuid primary key default gen_random_uuid(),
 store_id uuid not null references public.stores(id) on delete cascade,
 label text not null check(length(btrim(label)) between 1 and 40),
 active boolean not null default true,
 revision bigint not null default 1,
 unique(store_id,id)
);
create unique index local_service_table_active_label on pitacco_private.local_service_tables(store_id,lower(btrim(label))) where active;
create table pitacco_private.local_service_tabs(
 id uuid primary key default gen_random_uuid(),
 store_id uuid not null references public.stores(id) on delete cascade,
 table_id uuid,
 label text not null check(length(btrim(label)) between 1 and 40),
 status text not null default 'open' check(status in ('open','closed','cancelled')),
 open_request uuid not null,
 opened_by uuid not null,
 opened_at timestamptz not null default now(),
 ended_at timestamptz,
 ended_by uuid,
 unique(store_id,id),
 unique(store_id,open_request),
 foreign key(store_id,table_id) references pitacco_private.local_service_tables(store_id,id) on delete restrict,
 check((status='open' and ended_at is null and ended_by is null) or (status<>'open' and ended_at is not null and ended_by is not null))
);
create unique index local_service_one_open_tab_per_table on pitacco_private.local_service_tabs(store_id,table_id) where status='open' and table_id is not null;
create unique index local_service_one_standalone_label on pitacco_private.local_service_tabs(store_id,lower(btrim(label))) where status='open' and table_id is null;
-- Future checkout integration attaches a real, existing order exactly once.
-- No public writer is exposed until atomic checkout and close are implemented.
create table pitacco_private.local_service_tab_orders(
 store_id uuid not null,
 tab_id uuid not null,
 order_id uuid primary key references public.orders(id) on delete restrict,
 added_at timestamptz not null default now(),
 added_by uuid not null,
 foreign key(store_id,tab_id) references pitacco_private.local_service_tabs(store_id,id) on delete restrict
);
alter table pitacco_private.local_service_settings enable row level security;
alter table pitacco_private.local_service_tables enable row level security;
alter table pitacco_private.local_service_tabs enable row level security;
alter table pitacco_private.local_service_tab_orders enable row level security;
revoke all on pitacco_private.local_service_settings,pitacco_private.local_service_tables,pitacco_private.local_service_tabs,pitacco_private.local_service_tab_orders from public,anon,authenticated,service_role;

create or replace function public.pitacco_local_service_config(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $config$
declare cfg pitacco_private.local_service_settings%rowtype; rows jsonb;
begin
 if auth.uid() is null or not public.is_store_manager(p_store) then raise exception 'Sem permissão' using errcode='42501';end if;
 select * into cfg from pitacco_private.local_service_settings where store_id=p_store;
 select coalesce(jsonb_agg(jsonb_build_object('id',t.id,'label',t.label,'active',t.active,'revision',t.revision,'occupied',exists(select 1 from pitacco_private.local_service_tabs c where c.store_id=p_store and c.table_id=t.id and c.status='open')) order by t.label,t.id),'[]'::jsonb) into rows from pitacco_private.local_service_tables t where t.store_id=p_store;
 return jsonb_build_object('enabled',coalesce(cfg.enabled,false),'allow_standalone',coalesce(cfg.allow_standalone,false),'revision',coalesce(cfg.revision,0),'tables',rows);
end $config$;
revoke all on function public.pitacco_local_service_config(uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_local_service_config(uuid) to authenticated;

create or replace function public.pitacco_save_local_service_config(p_store uuid,p_enabled boolean,p_allow_standalone boolean,p_revision bigint)
returns jsonb language plpgsql security definer set search_path='' as $save$
declare cfg pitacco_private.local_service_settings%rowtype;
begin
 if auth.uid() is null or not public.is_store_manager(p_store) then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_enabled is null or p_allow_standalone is null or p_revision is null then raise exception 'Configuração inválida' using errcode='22023';end if;
 -- All config/table/open operations acquire this same store lock first.
 perform 1 from public.stores where id=p_store for update;
 insert into pitacco_private.local_service_settings(store_id) values(p_store) on conflict do nothing;
 select * into strict cfg from pitacco_private.local_service_settings where store_id=p_store for update;
 if cfg.revision<>p_revision then raise exception 'Configuração alterada. Atualize a tela.' using errcode='40001';end if;
 if exists(select 1 from pitacco_private.local_service_tabs c where c.store_id=p_store and c.status='open' and (not p_enabled or (c.table_id is null and not p_allow_standalone))) then raise exception 'Encerre as comandas abertas antes de desativar.' using errcode='55000';end if;
 update pitacco_private.local_service_settings set enabled=p_enabled,allow_standalone=p_allow_standalone,revision=revision+1,updated_at=now() where store_id=p_store;
 insert into public.operation_audit(store_id,actor,action,details) values(p_store,auth.uid(),'local_service_config_saved',jsonb_build_object('enabled',p_enabled,'allow_standalone',p_allow_standalone,'revision',cfg.revision+1));
 return public.pitacco_local_service_config(p_store);
end $save$;
revoke all on function public.pitacco_save_local_service_config(uuid,boolean,boolean,bigint) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_save_local_service_config(uuid,boolean,boolean,bigint) to authenticated;

create or replace function public.pitacco_save_local_service_table(p_store uuid,p_table uuid,p_label text,p_active boolean,p_revision bigint)
returns jsonb language plpgsql security definer set search_path='' as $table$
declare target pitacco_private.local_service_tables%rowtype; name_value text:=btrim(coalesce(p_label,''));
begin
 if auth.uid() is null or not public.is_store_manager(p_store) then raise exception 'Sem permissão' using errcode='42501';end if;
 if length(name_value) not between 1 and 40 or name_value ~ '[[:cntrl:]]' or p_active is null or p_revision is null then raise exception 'Mesa inválida' using errcode='22023';end if;
 perform 1 from public.stores where id=p_store for update;
 if p_table is null then
  if p_revision<>0 or not p_active then raise exception 'Mesa inválida' using errcode='22023';end if;
  if (select count(*) from pitacco_private.local_service_tables where store_id=p_store and active)>=200 then raise exception 'Limite de mesas ativas atingido';end if;
  insert into pitacco_private.local_service_tables(store_id,label) values(p_store,name_value) returning * into target;
 else
  select * into target from pitacco_private.local_service_tables where store_id=p_store and id=p_table for update;
  if not found then raise exception 'Mesa indisponível' using errcode='42501';end if;
  if target.revision<>p_revision then raise exception 'Mesa alterada. Atualize a tela.' using errcode='40001';end if;
  if (not p_active or name_value<>target.label) and exists(select 1 from pitacco_private.local_service_tabs where store_id=p_store and table_id=p_table and status='open') then raise exception 'Encerre a comanda aberta antes de alterar a mesa.' using errcode='55000';end if;
  if p_active and not target.active and (select count(*) from pitacco_private.local_service_tables where store_id=p_store and active)>=200 then raise exception 'Limite de mesas ativas atingido';end if;
  update pitacco_private.local_service_tables set label=name_value,active=p_active,revision=revision+1 where id=p_table and store_id=p_store returning * into target;
 end if;
 insert into public.operation_audit(store_id,actor,action,details) values(p_store,auth.uid(),'local_service_table_saved',jsonb_build_object('table_id',target.id,'label',target.label,'active',target.active,'revision',target.revision));
 return public.pitacco_local_service_config(p_store);
end $table$;
revoke all on function public.pitacco_save_local_service_table(uuid,uuid,text,boolean,bigint) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_save_local_service_table(uuid,uuid,text,boolean,bigint) to authenticated;

-- Private transactional primitive: use in the future canonical table checkout,
-- not as an independently callable waiter endpoint. Opening is not a sale.
create or replace function pitacco_private.local_service_open_tab(p_store uuid,p_request uuid,p_table uuid,p_label text)
returns uuid language plpgsql security definer set search_path='' as $open$
declare cfg pitacco_private.local_service_settings%rowtype; t pitacco_private.local_service_tables%rowtype; prior pitacco_private.local_service_tabs%rowtype; name_value text:=btrim(coalesce(p_label,'')); actor uuid:=auth.uid(); tid uuid;
begin
 if actor is null or not coalesce(public.is_store_manager(p_store) or pitacco_private.staff_has_capability(p_store,'orders.waiter'),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_request is null or p_request='00000000-0000-0000-0000-000000000000'::uuid then raise exception 'Solicitação inválida' using errcode='22023';end if;
 perform 1 from public.stores where id=p_store for update;
 select * into cfg from pitacco_private.local_service_settings where store_id=p_store;
 if not coalesce(cfg.enabled,false) then raise exception 'Atendimento local desativado' using errcode='55000';end if;
 if p_table is not null then
  select * into t from pitacco_private.local_service_tables where store_id=p_store and id=p_table and active;
  if not found then raise exception 'Mesa indisponível' using errcode='42501';end if;
  if name_value<>'' then raise exception 'Identificação inválida' using errcode='22023';end if;
  name_value:=t.label;
 elsif not cfg.allow_standalone or length(name_value) not between 1 and 40 or name_value ~ '[[:cntrl:]]' then
  raise exception 'Comanda avulsa indisponível ou inválida' using errcode='22023';
 end if;
 select * into prior from pitacco_private.local_service_tabs where store_id=p_store and open_request=p_request;
 if found then
  if prior.opened_by=actor and prior.table_id is not distinct from p_table and prior.label=name_value and prior.status='open' then return prior.id;end if;
  raise exception 'Solicitação já utilizada' using errcode='42501';
 end if;
 insert into pitacco_private.local_service_tabs(store_id,table_id,label,open_request,opened_by) values(p_store,p_table,name_value,p_request,actor) returning id into tid;
 insert into public.operation_audit(store_id,actor,action,details) values(p_store,actor,'local_service_tab_opened',jsonb_build_object('tab_id',tid,'table_id',p_table));
 return tid;
end $open$;
revoke all on function pitacco_private.local_service_open_tab(uuid,uuid,uuid,text) from public,anon,authenticated,service_role;

-- Only the manager can cancel an empty tab; populated tabs require a separate
-- validated financial/operational cancellation and closing transaction.
create or replace function pitacco_private.local_service_cancel_empty_tab(p_store uuid,p_tab uuid)
returns void language plpgsql security definer set search_path='' as $cancel$
declare target pitacco_private.local_service_tabs%rowtype;
begin
 if auth.uid() is null or not public.is_store_manager(p_store) then raise exception 'Sem permissão' using errcode='42501';end if;
 perform 1 from public.stores where id=p_store for update;
 select * into target from pitacco_private.local_service_tabs where id=p_tab and store_id=p_store for update;
 if not found then raise exception 'Comanda indisponível' using errcode='42501';end if;
 if target.status='cancelled' then return;end if;
 if target.status<>'open' or exists(select 1 from pitacco_private.local_service_tab_orders where store_id=p_store and tab_id=p_tab) then raise exception 'Comanda não pode ser cancelada como vazia' using errcode='55000';end if;
 update pitacco_private.local_service_tabs set status='cancelled',ended_by=auth.uid(),ended_at=now() where id=p_tab and store_id=p_store;
 insert into public.operation_audit(store_id,actor,action,details) values(p_store,auth.uid(),'local_service_empty_tab_cancelled',jsonb_build_object('tab_id',p_tab));
end $cancel$;
revoke all on function pitacco_private.local_service_cancel_empty_tab(uuid,uuid) from public,anon,authenticated,service_role;
notify pgrst,'reload schema';
commit;
