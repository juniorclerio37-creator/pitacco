-- #248: private assisted-menu intake; no changes to live catalogs.
begin;
create table pitacco_private.assisted_menu_requests (
 id uuid primary key default gen_random_uuid(),
 store_id uuid not null references public.stores(id),
 requested_by uuid not null references auth.users(id),
 source_link text not null default '' check(length(source_link)<=2048),
 notes text not null default '' check(length(notes)<=2000),
 status text not null default 'draft' check(status in ('draft','received','in_progress','needs_info','awaiting_review','completed','canceled')),
 catalog_draft jsonb not null default '[]'::jsonb,
 revision integer not null default 0,
 publish_summary jsonb,
 merchant_message text not null default '' check(length(merchant_message)<=2000),
 team_message text not null default '' check(length(team_message)<=2000),
 assigned_to uuid references auth.users(id),
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now()
);
create index assisted_menu_store_status on pitacco_private.assisted_menu_requests(store_id,status,created_at desc);
alter table pitacco_private.assisted_menu_requests enable row level security;
revoke all on pitacco_private.assisted_menu_requests from public,anon,authenticated;
insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
values('pitacco-assisted-menu','pitacco-assisted-menu',false,10485760,array['image/jpeg','image/png','image/webp','application/pdf']);
-- Merchant approval requires an actual membership in the requested store,
-- not the legacy global admin bypass in the general catalog importer.
create function pitacco_private.assisted_menu_merchant_allowed(p_store uuid)
returns boolean language sql stable set search_path='' as $$
 select auth.uid() is not null and exists(select 1 from public.store_members m
 where m.store_id=p_store and m.user_id=auth.uid() and m.role in ('gestor','lojista'))
$$;
revoke all on function pitacco_private.assisted_menu_merchant_allowed(uuid) from public,anon,authenticated;
create function public.pitacco_assisted_menu_object_allowed(p_name text,p_write boolean)
returns boolean language sql stable security definer set search_path='' as $$
 select auth.uid() is not null and p_name ~ '^[0-9a-f-]{36}/([1-9]|10)$' and exists(
 select 1 from pitacco_private.assisted_menu_requests r
 where r.id::text=split_part(p_name,'/',1) and (
 (pitacco_private.assisted_menu_merchant_allowed(r.store_id) and (not p_write or (r.status='draft' and r.requested_by=auth.uid())))
 or (not p_write and r.status not in ('draft','canceled') and auth.jwt()->>'aal'='aal2' and
 (public.pitacco_is_platform_owner() or exists(select 1 from pitacco_private.control_admins a where a.user_id=auth.uid() and a.active and 'assistance'=any(a.modules))))
 ))
$$;
revoke all on function public.pitacco_assisted_menu_object_allowed(text,boolean) from public,anon;
grant execute on function public.pitacco_assisted_menu_object_allowed(text,boolean) to authenticated;
create policy assisted_menu_private_read on storage.objects for select to authenticated
 using(bucket_id='pitacco-assisted-menu' and public.pitacco_assisted_menu_object_allowed(name,false));
create policy assisted_menu_private_insert on storage.objects for insert to authenticated
 with check(bucket_id='pitacco-assisted-menu' and public.pitacco_assisted_menu_object_allowed(name,true));
create function public.pitacco_assisted_menu_create(p_store uuid,p_link text,p_notes text)
returns uuid language plpgsql security definer set search_path='' as $$
declare v_id uuid; v_link text:=btrim(coalesce(p_link,'')); v_notes text:=btrim(coalesce(p_notes,''));
begin
 if not coalesce(pitacco_private.assisted_menu_merchant_allowed(p_store),false) then raise exception 'Acesso negado' using errcode='42501';end if;
 if length(v_link)>2048 or length(v_notes)>2000 or (v_link<>'' and v_link !~ '^https://[A-Za-z0-9.-]+(/[^[:space:]]*)?$') then raise exception 'Link HTTPS ou observações inválidos';end if;
 perform 1 from public.stores where id=p_store for update;
 if (select count(*) from pitacco_private.assisted_menu_requests where store_id=p_store and created_at>now()-interval '24 hours')>=10 then raise exception 'Limite diário de solicitações atingido';end if;
 if (select count(*) from pitacco_private.assisted_menu_requests where store_id=p_store and status in ('draft','received','in_progress','needs_info','awaiting_review'))>=5 then raise exception 'Limite de solicitações abertas atingido';end if;
 insert into pitacco_private.assisted_menu_requests(store_id,requested_by,source_link,notes) values(p_store,auth.uid(),v_link,v_notes) returning id into v_id;
 return v_id;
end $$;
create function public.pitacco_assisted_menu_submit(p_id uuid)
returns void language plpgsql security definer set search_path='' as $$
declare r pitacco_private.assisted_menu_requests%rowtype;
begin
 select * into r from pitacco_private.assisted_menu_requests where id=p_id for update;
 if not found or r.requested_by<>auth.uid() or not coalesce(pitacco_private.assisted_menu_merchant_allowed(r.store_id),false) then raise exception 'Acesso negado' using errcode='42501';end if;
 if r.status='received' then return;end if;
 if r.status<>'draft' then raise exception 'Solicitação indisponível';end if;
 if r.source_link='' and not exists(select 1 from storage.objects where bucket_id='pitacco-assisted-menu' and split_part(name,'/',1)=p_id::text) then raise exception 'Envie uma foto, PDF ou link';end if;
 update pitacco_private.assisted_menu_requests set status='received',updated_at=now() where id=p_id;
end $$;
create function public.pitacco_assisted_menu_cancel(p_id uuid)
returns void language plpgsql security definer set search_path='' as $$
declare r pitacco_private.assisted_menu_requests%rowtype;
begin
 select * into r from pitacco_private.assisted_menu_requests where id=p_id for update;
 if not found or not coalesce(pitacco_private.assisted_menu_merchant_allowed(r.store_id),false) then raise exception 'Acesso negado' using errcode='42501';end if;
 if r.status not in ('draft','received','needs_info','awaiting_review') then raise exception 'Solicitação em atendimento';end if;
 update pitacco_private.assisted_menu_requests set status='canceled',updated_at=now() where id=p_id;
end $$;
create function public.pitacco_assisted_menu_list(p_store uuid default null,p_page integer default 0)
returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
 if p_page is null or p_page<0 or p_page>10000 then raise exception 'Página inválida';end if;
 if p_store is null then perform pitacco_private.control_require('assistance',true);
 elsif not coalesce(pitacco_private.assisted_menu_merchant_allowed(p_store),false) then raise exception 'Acesso negado' using errcode='42501';end if;
 return (select coalesce(jsonb_agg(to_jsonb(x) order by x.created_at desc,x.id),'[]'::jsonb) from (
 select r.id,r.store_id,s.name as store_name,r.source_link,r.notes,r.status,r.team_message,r.merchant_message,r.revision,case when p_store is null or r.status in ('awaiting_review','completed') then r.catalog_draft else '[]'::jsonb end as catalog_draft,r.publish_summary,r.created_at,r.updated_at,
 (select coalesce(jsonb_agg(o.name order by o.name),'[]'::jsonb) from storage.objects o where o.bucket_id='pitacco-assisted-menu' and split_part(o.name,'/',1)=r.id::text) as attachments
 from pitacco_private.assisted_menu_requests r join public.stores s on s.id=r.store_id
 where (p_store is not null and r.store_id=p_store) or (p_store is null and r.status not in ('draft','canceled'))
 order by r.created_at desc,r.id limit 25 offset p_page*25)x);
end $$;
create function public.pitacco_assisted_menu_update(p_id uuid,p_status text,p_message text default '')
returns void language plpgsql security definer set search_path='' as $$
declare r pitacco_private.assisted_menu_requests%rowtype;
begin
 perform pitacco_private.control_require('assistance',true);
 select * into r from pitacco_private.assisted_menu_requests where id=p_id for update;
 if not found or r.status not in ('received','in_progress','needs_info','awaiting_review') or p_status is null or p_status not in ('in_progress','needs_info') then raise exception 'Transição inválida';end if;
 if p_status='needs_info' and length(btrim(coalesce(p_message,'')))<3 then raise exception 'Informe o esclarecimento necessário';end if;
 update pitacco_private.assisted_menu_requests set status=p_status,revision=revision+1,team_message=btrim(coalesce(p_message,'')),assigned_to=auth.uid(),updated_at=now() where id=p_id;
 insert into pitacco_private.control_audit(actor,action,store_id,details) values(auth.uid(),'assisted_menu_status',r.store_id,jsonb_build_object('id',p_id,'status',p_status));
end $$;
revoke all on function public.pitacco_assisted_menu_create(uuid,text,text),public.pitacco_assisted_menu_submit(uuid),public.pitacco_assisted_menu_cancel(uuid),public.pitacco_assisted_menu_list(uuid,integer),public.pitacco_assisted_menu_update(uuid,text,text) from public,anon;
grant execute on function public.pitacco_assisted_menu_create(uuid,text,text),public.pitacco_assisted_menu_submit(uuid),public.pitacco_assisted_menu_cancel(uuid),public.pitacco_assisted_menu_list(uuid,integer),public.pitacco_assisted_menu_update(uuid,text,text) to authenticated;
-- Strict validation before a draft is submitted for review. Never edits the active catalog.
create function pitacco_private.assisted_menu_validate(p_items jsonb)
returns void language plpgsql immutable set search_path='' as $$
declare p jsonb; g jsonb; o jsonb; v numeric; lo integer; hi integer; n integer:=0;
begin
 if jsonb_typeof(p_items) is distinct from 'array' then raise exception 'Lista inválida';end if;
 if jsonb_array_length(p_items) not between 1 and 300 or octet_length(p_items::text)>2000000 then raise exception 'Limite do cardápio excedido';end if;
 for p in select value from jsonb_array_elements(p_items) loop
  if jsonb_typeof(p) is distinct from 'object' or length(btrim(coalesce(p->>'name',''))) not between 2 and 120 or length(btrim(coalesce(p->>'category',''))) not between 1 and 80 or length(coalesce(p->>'description',''))>1000 then raise exception 'Revise nome, categoria e descrição';end if;
  if coalesce(p->>'image_url','')<>'' then raise exception 'Fotos de produtos devem ser cadastradas pelo editor após aprovação';end if;
  if jsonb_typeof(p->'price') is distinct from 'number' then raise exception 'Preço obrigatório';end if;
  v:=(p->>'price')::numeric;
  if v<=0 or v>100000 or v<>round(v,2) then raise exception 'Preço inválido';end if;
  if jsonb_typeof(p->'groups') is distinct from 'array' then raise exception 'Grupos inválidos';end if;
  if jsonb_array_length(p->'groups')>40 then raise exception 'Limite de grupos excedido';end if;
  for g in select value from jsonb_array_elements(p->'groups') loop
   if jsonb_typeof(g) is distinct from 'object' or length(btrim(coalesce(g->>'name',''))) not between 2 and 100 then raise exception 'Nome do grupo inválido';end if;
   if jsonb_typeof(g->'min') is distinct from 'number' or jsonb_typeof(g->'max') is distinct from 'number' or coalesce(g->>'min','') !~ '^[0-9]+$' or coalesce(g->>'max','') !~ '^[0-9]+$' then raise exception 'Limites do grupo inválidos';end if;
   lo:=(g->>'min')::int; hi:=(g->>'max')::int;
   if jsonb_typeof(g->'options') is distinct from 'array' then raise exception 'Complementos inválidos';end if;
   if jsonb_array_length(g->'options') not between 1 and 100 or lo<0 or hi<1 or lo>hi or hi>jsonb_array_length(g->'options') then raise exception 'Revise os limites do grupo';end if;
   for o in select value from jsonb_array_elements(g->'options') loop
    if jsonb_typeof(o) is distinct from 'object' or length(btrim(coalesce(o->>'name',''))) not between 1 and 100 or jsonb_typeof(o->'price') is distinct from 'number' then raise exception 'Complemento inválido';end if;
    v:=(o->>'price')::numeric;
    if v<0 or v>100000 or v<>round(v,2) then raise exception 'Preço de complemento inválido';end if;
    n:=n+1;
   end loop;
  end loop;
 end loop;
 if n>12000 then raise exception 'Limite de complementos excedido';end if;
end $$;
revoke all on function pitacco_private.assisted_menu_validate(jsonb) from public,anon,authenticated;
create function public.pitacco_assisted_menu_save_catalog(p_id uuid,p_revision integer,p_items jsonb,p_review boolean)
returns void language plpgsql security definer set search_path='' as $$
declare r pitacco_private.assisted_menu_requests%rowtype; p jsonb; g jsonb; o jsonb;
begin
 perform pitacco_private.control_require('assistance',true);
 select * into r from pitacco_private.assisted_menu_requests where id=p_id for update;
 if not found or r.status not in ('received','in_progress','needs_info','awaiting_review') or p_revision is distinct from r.revision then raise exception 'Solicitação alterada. Atualize antes de continuar';end if;
 if p_review is null then raise exception 'Ação inválida';end if;
 -- Check draft shape even when incomplete. Explicit allowlists prevent hidden fields.
 if jsonb_typeof(p_items) is distinct from 'array' then raise exception 'Rascunho inválido';end if;
 if jsonb_array_length(p_items)>300 or octet_length(p_items::text)>2000000 then raise exception 'Limite do rascunho excedido';end if;
 for p in select value from jsonb_array_elements(p_items) loop
  if jsonb_typeof(p) is distinct from 'object' then raise exception 'Produto inválido';end if;
  if p-array['name','category','description','price','active','groups','photo_path']<>'{}'::jsonb or jsonb_typeof(p->'name') is distinct from 'string' or jsonb_typeof(p->'category') is distinct from 'string' or jsonb_typeof(p->'description') is distinct from 'string' or p->'active' is distinct from 'true'::jsonb or jsonb_typeof(p->'groups') is distinct from 'array' or coalesce(jsonb_typeof(p->'price'),'missing') not in ('number','null') then raise exception 'Estrutura de produto inválida';end if;
  if p ? 'photo_path' and (jsonb_typeof(p->'photo_path') is distinct from 'string' or (p->>'photo_path'<>'' and (p->>'photo_path' !~ ('^'||r.id::text||'/[0-9a-f-]{36}[.]jpg$') or not exists(select 1 from storage.objects where bucket_id='pitacco-assisted-product-photos' and name=p->>'photo_path')))) then raise exception 'Foto do rascunho inválida';end if;
  if jsonb_array_length(p->'groups')>40 then raise exception 'Limite de grupos excedido';end if;
  for g in select value from jsonb_array_elements(p->'groups') loop
   if jsonb_typeof(g) is distinct from 'object' then raise exception 'Grupo inválido';end if;
   if g-array['name','min','max','sort_order','options']<>'{}'::jsonb or jsonb_typeof(g->'name') is distinct from 'string' or jsonb_typeof(g->'options') is distinct from 'array' or coalesce(jsonb_typeof(g->'min'),'missing') not in ('number','null') or coalesce(jsonb_typeof(g->'max'),'missing') not in ('number','null') or coalesce(g->>'sort_order','') !~ '^[0-9]{1,2}$' then raise exception 'Estrutura de grupo inválida';end if;
   if jsonb_array_length(g->'options')>100 then raise exception 'Limite de complementos excedido';end if;
   for o in select value from jsonb_array_elements(g->'options') loop
    if jsonb_typeof(o) is distinct from 'object' then raise exception 'Complemento inválido';end if;
    if o-array['name','price','available','sort_order']<>'{}'::jsonb or jsonb_typeof(o->'name') is distinct from 'string' or coalesce(jsonb_typeof(o->'price'),'missing') not in ('number','null') or o->'available' is distinct from 'true'::jsonb or coalesce(o->>'sort_order','') !~ '^[0-9]{1,2}$' then raise exception 'Estrutura de complemento inválida';end if;
   end loop;
  end loop;
 end loop;
 if p_review then perform pitacco_private.assisted_menu_validate(p_items);
 else
  if jsonb_typeof(p_items) is distinct from 'array' then raise exception 'Rascunho inválido';end if;
  if jsonb_array_length(p_items)>300 or octet_length(p_items::text)>2000000 then raise exception 'Limite do rascunho excedido';end if;
 end if;
 update pitacco_private.assisted_menu_requests set catalog_draft=p_items,revision=revision+1,status=case when p_review then 'awaiting_review' else 'in_progress' end,assigned_to=auth.uid(),updated_at=now() where id=p_id;
 insert into pitacco_private.control_audit(actor,action,store_id,details) values(auth.uid(),'assisted_menu_draft',r.store_id,jsonb_build_object('id',p_id,'review',p_review));
end $$;
create function public.pitacco_assisted_menu_feedback(p_id uuid,p_revision integer,p_message text)
returns void language plpgsql security definer set search_path='' as $$
declare r pitacco_private.assisted_menu_requests%rowtype;
begin
 select * into r from pitacco_private.assisted_menu_requests where id=p_id for update;
 if not found or not coalesce(pitacco_private.assisted_menu_merchant_allowed(r.store_id),false) then raise exception 'Acesso negado' using errcode='42501';end if;
 if r.status not in ('awaiting_review','needs_info') or p_revision is distinct from r.revision then raise exception 'Solicitação alterada. Atualize a página';end if;
 if length(btrim(coalesce(p_message,''))) not between 3 and 2000 then raise exception 'Informe a correção ou esclarecimento';end if;
 update pitacco_private.assisted_menu_requests set merchant_message=btrim(p_message),status='in_progress',revision=revision+1,updated_at=now() where id=p_id;
 insert into pitacco_private.assisted_menu_events(request_id,audience,kind) values(p_id,'team','feedback');
end $$;
create function public.pitacco_assisted_menu_publish(p_id uuid,p_revision integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare r pitacco_private.assisted_menu_requests%rowtype; result jsonb; p jsonb; items jsonb:='[]'::jsonb; photo text; dest text;
begin
 select * into r from pitacco_private.assisted_menu_requests where id=p_id for update;
 if not found or not coalesce(pitacco_private.assisted_menu_merchant_allowed(r.store_id),false) then raise exception 'Acesso negado' using errcode='42501';end if;
 if r.status='completed' then return r.publish_summary;end if;
 if r.status<>'awaiting_review' or p_revision is distinct from r.revision then raise exception 'Rascunho alterado. Revise a versão atual';end if;
 perform pitacco_private.assisted_menu_validate(r.catalog_draft);
 -- Merchant copies reviewed images to its own product-photo namespace only after explicit approval.
 for p in select value from jsonb_array_elements(r.catalog_draft) loop
  photo:=coalesce(p->>'photo_path','');
  if photo<>'' then
   if photo !~ ('^'||r.id::text||'/[0-9a-f-]{36}[.]jpg$') then raise exception 'Foto inválida';end if;
   dest:='products/'||r.store_id::text||'/'||split_part(photo,'/',2);
   if not exists(select 1 from storage.objects where bucket_id='pitacco-media' and name=dest) then raise exception 'Foto ainda não preparada. Tente publicar novamente';end if;
   p:=jsonb_set(p,'{image_url}',to_jsonb('https://api.pitacco.com.br/storage/v1/object/public/pitacco-media/'||dest),true);
  end if;
  items:=items||jsonb_build_array(p-'photo_path');
 end loop;
 result:=public.pitacco_menu_import_apply(r.store_id,items,'add','assistido:'||r.id::text);
 if (result->>'saved') is distinct from 'true' then raise exception 'Importação não confirmada';end if;
 update pitacco_private.assisted_menu_requests set status='completed',publish_summary=result,revision=revision+1,updated_at=now() where id=p_id;
 return result;
end $$;
revoke all on function public.pitacco_assisted_menu_save_catalog(uuid,integer,jsonb,boolean),public.pitacco_assisted_menu_feedback(uuid,integer,text),public.pitacco_assisted_menu_publish(uuid,integer) from public,anon;
grant execute on function public.pitacco_assisted_menu_save_catalog(uuid,integer,jsonb,boolean),public.pitacco_assisted_menu_feedback(uuid,integer,text),public.pitacco_assisted_menu_publish(uuid,integer) to authenticated;
-- Draft product images remain private until the merchant approves publication.
insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
values('pitacco-assisted-product-photos','pitacco-assisted-product-photos',false,2097152,array['image/jpeg']);
create function public.pitacco_assisted_photo_allowed(p_name text,p_write boolean)
returns boolean language sql stable security definer set search_path='' as $$
 select auth.uid() is not null and p_name ~ '^[0-9a-f-]{36}/[0-9a-f-]{36}[.]jpg$' and exists(
 select 1 from pitacco_private.assisted_menu_requests r where r.id::text=split_part(p_name,'/',1) and (
 (not p_write and r.status in ('awaiting_review','completed') and pitacco_private.assisted_menu_merchant_allowed(r.store_id))
 or (auth.jwt()->>'aal'='aal2' and (public.pitacco_is_platform_owner() or exists(
 select 1 from pitacco_private.control_admins a where a.user_id=auth.uid() and a.active and 'assistance'=any(a.modules)))
 and ((not p_write and r.status not in ('draft','canceled')) or
 (p_write and r.status in ('received','in_progress','needs_info') and
 (select count(*) from storage.objects o where o.bucket_id='pitacco-assisted-product-photos' and split_part(o.name,'/',1)=r.id::text)<600)))
 ))
$$;
revoke all on function public.pitacco_assisted_photo_allowed(text,boolean) from public,anon;
grant execute on function public.pitacco_assisted_photo_allowed(text,boolean) to authenticated;
create policy assisted_product_photo_read on storage.objects for select to authenticated
 using(bucket_id='pitacco-assisted-product-photos' and public.pitacco_assisted_photo_allowed(name,false));
create policy assisted_product_photo_insert on storage.objects for insert to authenticated
 with check(bucket_id='pitacco-assisted-product-photos' and public.pitacco_assisted_photo_allowed(name,true));
-- Persistent in-panel alerts, generated in the same transaction as status changes.
create table pitacco_private.assisted_menu_events(
 id uuid primary key default gen_random_uuid(),
 request_id uuid not null references pitacco_private.assisted_menu_requests(id) on delete cascade,
 audience text not null check(audience in ('merchant','team')),
 kind text not null check(kind in ('received','in_progress','needs_info','awaiting_review','completed','canceled','feedback')),
 created_at timestamptz not null default now()
);
create index assisted_menu_events_recent on pitacco_private.assisted_menu_events(created_at desc);
create table pitacco_private.assisted_menu_event_reads(
 event_id uuid not null references pitacco_private.assisted_menu_events(id) on delete cascade,
 user_id uuid not null references auth.users(id) on delete cascade,
 read_at timestamptz not null default now(),
 primary key(event_id,user_id)
);
alter table pitacco_private.assisted_menu_events enable row level security;
alter table pitacco_private.assisted_menu_event_reads enable row level security;
revoke all on pitacco_private.assisted_menu_events,pitacco_private.assisted_menu_event_reads from public,anon,authenticated;
create function pitacco_private.assisted_menu_event_trigger()
returns trigger language plpgsql set search_path='' as $$
declare target text; event_kind text;
begin
 if new.status='received' and old.status='draft' then target:='team';event_kind:='received';
 elsif new.status='canceled' and old.status not in ('draft','canceled') then target:='team';event_kind:='canceled';
 elsif new.status='completed' and old.status<>'completed' then target:='merchant';event_kind:='completed';
 elsif new.status in ('awaiting_review','needs_info') and (new.status is distinct from old.status or new.revision is distinct from old.revision) then target:='merchant';event_kind:=new.status;
 elsif new.status='in_progress' and old.status='received' then target:='merchant';event_kind:='in_progress';
 end if;
 if target is not null then insert into pitacco_private.assisted_menu_events(request_id,audience,kind) values(new.id,target,event_kind);end if;
 return new;
end $$;
revoke all on function pitacco_private.assisted_menu_event_trigger() from public,anon,authenticated;
create trigger assisted_menu_status_event after update on pitacco_private.assisted_menu_requests for each row execute function pitacco_private.assisted_menu_event_trigger();
create function public.pitacco_assisted_menu_notifications(p_store uuid default null,p_read uuid default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare scope_audience text;
begin
 if p_store is null then perform pitacco_private.control_require('assistance',true);scope_audience:='team';
 else
  if not coalesce(pitacco_private.assisted_menu_merchant_allowed(p_store),false) then raise exception 'Acesso negado' using errcode='42501';end if;
  scope_audience:='merchant';
 end if;
 if p_read is not null then
  insert into pitacco_private.assisted_menu_event_reads(event_id,user_id)
  select e.id,auth.uid() from pitacco_private.assisted_menu_events e join pitacco_private.assisted_menu_requests r on r.id=e.request_id
  where e.id=p_read and e.audience=scope_audience and (p_store is null or r.store_id=p_store)
  on conflict do nothing;
 end if;
 return (select coalesce(jsonb_agg(to_jsonb(x) order by x.created_at desc,x.id),'[]'::jsonb) from (
 select e.id,e.request_id,e.kind,e.created_at,s.name as store_name,r.status
 from pitacco_private.assisted_menu_events e join pitacco_private.assisted_menu_requests r on r.id=e.request_id join public.stores s on s.id=r.store_id
 where e.audience=scope_audience and (p_store is null or r.store_id=p_store)
 and not exists(select 1 from pitacco_private.assisted_menu_event_reads v where v.event_id=e.id and v.user_id=auth.uid())
 order by e.created_at desc,e.id limit 20)x);
end $$;
revoke all on function public.pitacco_assisted_menu_notifications(uuid,uuid) from public,anon;
grant execute on function public.pitacco_assisted_menu_notifications(uuid,uuid) to authenticated;
commit;
