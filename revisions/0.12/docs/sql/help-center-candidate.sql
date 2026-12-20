-- Additive candidate for the existing Pitacco support RPC. Apply only after
-- verifying the existing support tables/functions and running the isolated tests.
begin;
create table if not exists pitacco_private.support_ticket_images(
 ticket_id uuid primary key references public.pitacco_support_tickets(id) on delete cascade,
 mime text not null check(mime in ('image/png','image/jpeg')),
 image_bytes bytea not null check(octet_length(image_bytes) between 8 and 1572864),
 created_at timestamptz not null default now()
);
alter table pitacco_private.support_ticket_images enable row level security;
revoke all on pitacco_private.support_ticket_images from public,anon,authenticated;
create table if not exists pitacco_private.help_feedback(
 store_id uuid not null references public.stores(id) on delete cascade,
 actor uuid not null references auth.users(id) on delete cascade,
 article text not null check(article in ('publish','setup','products','pizza','orders','printing','manual-print','delivery-area','couriers','marketplaces','multishop','pix','profit','loyalty','credit')),
 helpful boolean not null,
 updated_at timestamptz not null default now(),
 primary key(store_id,actor,article)
);
alter table pitacco_private.help_feedback enable row level security;
revoke all on pitacco_private.help_feedback from public,anon,authenticated;

create or replace function public.pitacco_support_help_capabilities()
returns jsonb language sql stable security invoker set search_path='' as $$
 select jsonb_build_object('attachments',auth.uid() is not null,'feedback',auth.uid() is not null)
$$;
revoke all on function public.pitacco_support_help_capabilities() from public,anon,authenticated;
grant execute on function public.pitacco_support_help_capabilities() to authenticated;

create or replace function public.pitacco_support_create_with_image(p_store uuid,p_category text,p_subject text,p_description text,p_mime text,p_image text)
returns uuid language plpgsql security definer set search_path='' as $$
declare ticket uuid; bytes bytea;
begin
 if auth.uid() is null or p_store is null or not(public.is_store_manager(p_store) or public.pitacco_is_platform_owner()) then
  raise exception 'Acesso não autorizado' using errcode='42501';
 end if;
 if p_mime is null or p_mime not in ('image/png','image/jpeg') or p_image is null or length(p_image)>2097152 then
  raise exception 'Imagem inválida ou maior que 1,5 MB';
 end if;
 bytes:=pg_catalog.decode(p_image,'base64');
 if octet_length(bytes) not between 8 and 1572864 or
 (p_mime='image/png' and substring(bytes from 1 for 8)<>pg_catalog.decode('89504e470d0a1a0a','hex')) or
 (p_mime='image/jpeg' and substring(bytes from 1 for 3)<>pg_catalog.decode('ffd8ff','hex')) then
  raise exception 'Arquivo de imagem inválido';
 end if;
 ticket:=public.pitacco_support_create(p_store,p_category,p_subject,p_description);
 insert into pitacco_private.support_ticket_images(ticket_id,mime,image_bytes) values(ticket,p_mime,bytes);
 return ticket;
end $$;
revoke all on function public.pitacco_support_create_with_image(uuid,text,text,text,text,text) from public,anon,authenticated;
grant execute on function public.pitacco_support_create_with_image(uuid,text,text,text,text,text) to authenticated;
create or replace function public.pitacco_support_image(p_ticket uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare target_store uuid; result jsonb;
begin
 select store_id into target_store from public.pitacco_support_tickets where id=p_ticket;
 if auth.uid() is null or target_store is null or not(public.is_store_manager(target_store) or public.pitacco_is_platform_owner()) then
  raise exception 'Chamado indisponível' using errcode='42501';
 end if;
 select jsonb_build_object('mime',i.mime,'base64',pg_catalog.encode(i.image_bytes,'base64')) into result
 from pitacco_private.support_ticket_images i where i.ticket_id=p_ticket;
 return result;
end $$;
revoke all on function public.pitacco_support_image(uuid) from public,anon,authenticated;
grant execute on function public.pitacco_support_image(uuid) to authenticated;
create or replace function public.pitacco_help_feedback(p_store uuid,p_article text,p_helpful boolean)
returns boolean language plpgsql security definer set search_path='' as $$
begin
 if auth.uid() is null or p_store is null or not(public.is_store_manager(p_store) or public.pitacco_is_platform_owner()) then
  raise exception 'Acesso não autorizado' using errcode='42501';
 end if;
 if p_helpful is null then raise exception 'Avaliação inválida';end if;
 insert into pitacco_private.help_feedback(store_id,actor,article,helpful) values(p_store,auth.uid(),p_article,p_helpful)
 on conflict(store_id,actor,article) do update set helpful=excluded.helpful,updated_at=now();
 return true;
end $$;
revoke all on function public.pitacco_help_feedback(uuid,text,boolean) from public,anon,authenticated;
grant execute on function public.pitacco_help_feedback(uuid,text,boolean) to authenticated;
-- No public URL, no direct table grants, and no modification of existing tickets.
notify pgrst,'reload schema';
commit;
