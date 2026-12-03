-- Recheck authoritative order state at claim AND local queue authorization.
-- Preserve explicit manual reprints and historical audit rows.
begin;
create or replace function pitacco_private.print_job_is_current(j public.print_jobs)
returns boolean language sql stable security definer set search_path='' as $$
 select case when j.request_id is not null and j.request_id <> '00000000-0000-0000-0000-000000000000'::uuid
  then true
  else exists(select 1 from public.orders o
   where o.id=j.order_id and o.store_id=j.store_id and o.status='accepted'
   and o.accepted_at is not null and o.accepted_at<=now()+interval '1 minute'
   and o.accepted_at>=now()-interval '2 hours'
   and j.created_at>=now()-interval '2 hours'
   and (o.created_at>=now()-interval '2 hours' or
        nullif(to_jsonb(o)->>'scheduled_release_at','') is not null)
   and upper(coalesce(o.receipt->>'ifood_status','')) not in ('CONCLUDED','CANCELLED','CANCELED')
   and (o.preparation_status in ('preparing','ready') or (
      -- An immediately paid counter sale still needs its original receipt.
      o.preparation_status='completed' and o.source='proprio'
      and lower(coalesce(o.receipt->>'merchant_sale_mode',o.receipt->>'sale_mode',o.receipt->>'logistics',o.channel,'')) in ('balcao','balcão','counter')
      and o.created_at>=now()-interval '2 minutes'
      and j.created_at>=now()-interval '2 minutes'))
   and not exists(select 1 from public.deliveries d where d.order_id=o.id and d.store_id=o.store_id and d.status in ('entregue','cancelada'))
   and exists(select 1 from public.print_sectors s where s.store_id=j.store_id and s.sector=j.sector and s.enabled
    and (case when j.sector='pitacco_cozinha' then s.kitchen_enabled_since is not null and o.accepted_at>=s.kitchen_enabled_since
     else not exists(select 1 from pitacco_private.auto_print_preferences p where p.store_id=j.store_id and (not p.enabled or o.accepted_at<p.enabled_since)) end))
  ) end
$$;
revoke all on function pitacco_private.print_job_is_current(public.print_jobs) from public,anon,authenticated;
create or replace function public.claim_print_jobs(p_store uuid,p_device uuid)
returns setof public.print_jobs language plpgsql security definer set search_path=''
as $function$
begin
 if (select auth.uid()) is null or not public.is_store_manager(p_store) or not exists(
  select 1 from public.print_devices where store_id=p_store and device_id=p_device
 ) then raise exception 'Dispositivo nao autorizado'; end if;
 with picked as (
  select j.id from public.print_jobs j where j.store_id=p_store and j.state='pending' and j.device_id is null
   and pitacco_private.print_job_is_current(j)
  order by j.created_at,j.id for update skip locked limit 100
 ) update public.print_jobs j set device_id=p_device,state='claimed',updated_at=now()
 from picked where j.id=picked.id;
 return query
 select (pg_catalog.jsonb_populate_record(j,pg_catalog.jsonb_build_object('receipt',
   case when c.phone_number is not null or c.phone_localizer is not null then
     j.receipt || pg_catalog.jsonb_strip_nulls(pg_catalog.jsonb_build_object(
       'phone',c.phone_number,'localizer',c.phone_localizer,'phone_localizer_expiration',c.phone_expires_at))
   else j.receipt end))).*
 from public.print_jobs j
 left join lateral (
   select ct.phone_number,ct.phone_localizer,ct.phone_expires_at
   from public.orders o
   join public.deliveries d on d.order_id=o.id and d.store_id=o.store_id
   join public.pitacco_delivery_customer_contacts ct on ct.delivery_id=d.id and ct.store_id=d.store_id
   where o.id=j.order_id and o.store_id=j.store_id and o.source='ifood' and o.status='accepted'
     and o.preparation_status<>'completed' and d.source='ifood' and d.logistics_provider='loja'
     and d.status not in ('cancelada','entregue')
     and (ct.phone_expires_at is null or ct.phone_expires_at>now())
   order by ct.updated_at desc limit 1
 ) c on true
 where j.store_id=p_store and j.device_id=p_device and j.state<>'submitted' and pitacco_private.print_job_is_current(j)
 order by (j.state in ('claimed','saved')) desc,j.created_at,j.id limit 100;
end
$function$;
revoke all on function public.claim_print_jobs(uuid,uuid) from public,anon;
grant execute on function public.claim_print_jobs(uuid,uuid) to authenticated;

create or replace function public.pitacco_windows_print_authorized_ids(p_store uuid,p_device uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
 if auth.uid() is null or not public.is_store_manager(p_store) or not exists(
  select 1 from public.print_devices where store_id=p_store and device_id=p_device
 ) then raise exception 'Dispositivo nao autorizado' using errcode='42501';end if;
 return (select coalesce(jsonb_agg(j.id),'[]'::jsonb) from public.print_jobs j
  where j.store_id=p_store and j.device_id=p_device and j.state in ('claimed','saved','error')
  and pitacco_private.print_job_is_current(j));
end $$;
revoke all on function public.pitacco_windows_print_authorized_ids(uuid,uuid) from public,anon,authenticated;
grant execute on function public.pitacco_windows_print_authorized_ids(uuid,uuid) to authenticated;
notify pgrst,'reload schema';
commit;
