-- #248: private assisted-menu intake; no changes to live catalogs.
begin;
create table pitacco_private.assisted_menu_requests (
 id uuid primary key default gen_random_uuid(),
 store_id uuid not null references public.stores(id),
 requested_by uuid not null references auth.users(id),
 source_link text not null default '' check(length(source_link)<=2048),
 notes text not null default '' check(length(notes)<=2000),
 status text not null default 'draft' check(status in ('draft','received','in_progress','needs_info','canceled')),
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
create function public.pitacco_assisted_menu_object_allowed(p_name text,p_write boolean)
returns boolean language sql stable security definer set search_path='' as $$
 select auth.uid() is not null and p_name ~ '^[0-9a-f-]{36}/([1-9]|10)$' and exists(
 select 1 from pitacco_private.assisted_menu_requests r
 where r.id::text=split_part(p_name,'/',1) and (
 (public.pitacco_menu_import_allowed(r.store_id) and (not p_write or (r.status='draft' and r.requested_by=auth.uid())))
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
 if not coalesce(public.pitacco_menu_import_allowed(p_store),false) then raise exception 'Acesso negado' using errcode='42501';end if;
 if length(v_link)>2048 or length(v_notes)>2000 or (v_link<>'' and v_link !~ '^https://[A-Za-z0-9.-]+(/[^[:space:]]*)?$') then raise exception 'Link HTTPS ou observações inválidos';end if;
 perform 1 from public.stores where id=p_store for update;
 if (select count(*) from pitacco_private.assisted_menu_requests where store_id=p_store and created_at>now()-interval '24 hours')>=10 then raise exception 'Limite diário de solicitações atingido';end if;
 if (select count(*) from pitacco_private.assisted_menu_requests where store_id=p_store and status in ('draft','received','in_progress','needs_info'))>=5 then raise exception 'Limite de solicitações abertas atingido';end if;
 insert into pitacco_private.assisted_menu_requests(store_id,requested_by,source_link,notes) values(p_store,auth.uid(),v_link,v_notes) returning id into v_id;
 return v_id;
end $$;
create function public.pitacco_assisted_menu_submit(p_id uuid)
returns void language plpgsql security definer set search_path='' as $$
declare r pitacco_private.assisted_menu_requests%rowtype;
begin
 select * into r from pitacco_private.assisted_menu_requests where id=p_id for update;
 if not found or r.requested_by<>auth.uid() or not coalesce(public.pitacco_menu_import_allowed(r.store_id),false) then raise exception 'Acesso negado' using errcode='42501';end if;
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
 if not found or not coalesce(public.pitacco_menu_import_allowed(r.store_id),false) then raise exception 'Acesso negado' using errcode='42501';end if;
 if r.status not in ('draft','received','needs_info') then raise exception 'Solicitação em atendimento';end if;
 update pitacco_private.assisted_menu_requests set status='canceled',updated_at=now() where id=p_id;
end $$;
create function public.pitacco_assisted_menu_list(p_store uuid default null,p_page integer default 0)
returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
 if p_page is null or p_page<0 or p_page>10000 then raise exception 'Página inválida';end if;
 if p_store is null then perform pitacco_private.control_require('assistance',true);
 elsif not coalesce(public.pitacco_menu_import_allowed(p_store),false) then raise exception 'Acesso negado' using errcode='42501';end if;
 return (select coalesce(jsonb_agg(to_jsonb(x) order by x.created_at desc,x.id),'[]'::jsonb) from (
 select r.id,r.store_id,s.name as store_name,r.source_link,r.notes,r.status,r.team_message,r.created_at,r.updated_at,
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
 if not found or r.status not in ('received','in_progress','needs_info') or p_status is null or p_status not in ('in_progress','needs_info') then raise exception 'Transição inválida';end if;
 if p_status='needs_info' and length(btrim(coalesce(p_message,'')))<3 then raise exception 'Informe o esclarecimento necessário';end if;
 update pitacco_private.assisted_menu_requests set status=p_status,team_message=btrim(coalesce(p_message,'')),assigned_to=auth.uid(),updated_at=now() where id=p_id;
 insert into pitacco_private.control_audit(actor,action,store_id,details) values(auth.uid(),'assisted_menu_status',r.store_id,jsonb_build_object('id',p_id,'status',p_status));
end $$;
revoke all on function public.pitacco_assisted_menu_create(uuid,text,text),public.pitacco_assisted_menu_submit(uuid),public.pitacco_assisted_menu_cancel(uuid),public.pitacco_assisted_menu_list(uuid,integer),public.pitacco_assisted_menu_update(uuid,text,text) from public,anon;
grant execute on function public.pitacco_assisted_menu_create(uuid,text,text),public.pitacco_assisted_menu_submit(uuid),public.pitacco_assisted_menu_cancel(uuid),public.pitacco_assisted_menu_list(uuid,integer),public.pitacco_assisted_menu_update(uuid,text,text) to authenticated;
commit;
