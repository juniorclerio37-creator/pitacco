-- #401 draft: private storage, own-account access only.
-- Apply in isolated rehearsal first. No public access or marketplace grants.
begin;
insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
values('courier-profile-photos','courier-profile-photos',false,262144,array['image/jpeg'])
on conflict(id) do nothing;
do $$begin
 if not exists(select 1 from storage.buckets where id='courier-profile-photos' and public is false
  and file_size_limit=262144 and allowed_mime_types=array['image/jpeg']) then
  raise exception 'Unexpected courier photo bucket configuration';
 end if;
end$$;
-- Restrict all access to the fixed object name of the authenticated courier.
-- Other delivery data and existing storage policies remain untouched.
drop policy if exists courier_photo_read_own on storage.objects;
create policy courier_photo_read_own on storage.objects for select to authenticated
using(bucket_id='courier-profile-photos' and name=(select auth.uid())::text||'/profile.jpg'
 and (select public.pitacco_courier_session_ready()) is true);
-- No direct client write: only the authenticated, bounded re-encoding service
-- may create or replace a photo. Deletion by its owner remains possible.
drop policy if exists courier_photo_insert_own on storage.objects;
drop policy if exists courier_photo_update_own on storage.objects;
drop policy if exists courier_photo_delete_own on storage.objects;
create policy courier_photo_delete_own on storage.objects for delete to authenticated
using(bucket_id='courier-profile-photos' and name=(select auth.uid())::text||'/profile.jpg'
 and (select public.pitacco_courier_session_ready()) is true);
drop policy if exists courier_photo_isolation on storage.objects;
drop policy if exists courier_photo_anon_deny on storage.objects;
create policy courier_photo_anon_deny on storage.objects as restrictive for all to anon
using(bucket_id<>'courier-profile-photos') with check(bucket_id<>'courier-profile-photos');
drop policy if exists courier_photo_isolation_read on storage.objects;
create policy courier_photo_isolation_read on storage.objects as restrictive for select to authenticated
using(bucket_id<>'courier-profile-photos' or (name=(select auth.uid())::text||'/profile.jpg'
 and (select public.pitacco_courier_session_ready()) is true));
drop policy if exists courier_photo_isolation_delete on storage.objects;
create policy courier_photo_isolation_delete on storage.objects as restrictive for delete to authenticated
using(bucket_id<>'courier-profile-photos' or (name=(select auth.uid())::text||'/profile.jpg'
 and (select public.pitacco_courier_session_ready()) is true));
drop policy if exists courier_photo_direct_insert_deny on storage.objects;
create policy courier_photo_direct_insert_deny on storage.objects as restrictive for insert to authenticated
with check(bucket_id<>'courier-profile-photos');
drop policy if exists courier_photo_direct_update_deny on storage.objects;
create policy courier_photo_direct_update_deny on storage.objects as restrictive for update to authenticated
using(bucket_id<>'courier-profile-photos') with check(bucket_id<>'courier-profile-photos');

-- Atomic per-account cooldown; callable only by the upload service after
-- Auth and the caller's session-ready RPC have both succeeded.
create table if not exists pitacco_private.courier_photo_upload_gate(
 user_id uuid primary key references auth.users(id) on delete cascade,
 next_at timestamptz not null
);
alter table pitacco_private.courier_photo_upload_gate enable row level security;
revoke all on pitacco_private.courier_photo_upload_gate from public,anon,authenticated,service_role;
create or replace function public.pitacco_reserve_courier_photo_upload(p_user uuid)
returns boolean language plpgsql security definer set search_path='' as $gate$
declare reserved uuid;
begin
 if p_user is null or not exists(select 1 from public.couriers c where c.user_id=p_user and c.active and c.fleet_type='propria')
 or not exists(select 1 from public.pitacco_courier_auth_state a where a.user_id=p_user and a.must_change_password is false) then return false;end if;
 insert into pitacco_private.courier_photo_upload_gate(user_id,next_at)
 values(p_user,clock_timestamp()+interval '15 seconds')
 on conflict(user_id) do update set next_at=excluded.next_at
 where courier_photo_upload_gate.next_at<=clock_timestamp()
 returning user_id into reserved;
 return reserved is not null;
end $gate$;
revoke all on function public.pitacco_reserve_courier_photo_upload(uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_reserve_courier_photo_upload(uuid) to service_role;

-- Server-only lookup. Never expose account IDs or storage paths to customers.
-- Reuse the existing tracking function for token validity and expiry.
create or replace function public.pitacco_tracking_courier_photo_path(p_token uuid)
returns text language plpgsql stable security definer set search_path='' as $f$
declare tracking jsonb; path text;
begin
 if p_token is null then return null;end if;
 tracking:=public.pitacco_track_public_order(p_token);
 if tracking is null or tracking->>'status' is distinct from 'accepted'
 or tracking->>'fulfillment' is distinct from 'delivery'
 or tracking->>'delivery_status' is distinct from 'retirada'
 or coalesce(tracking->>'own_delivery_notice','')<>''
 or coalesce(tracking->>'partner_delivery_notice','')<>'' then return null;end if;
 select c.user_id::text||'/profile.jpg' into path
 from public.public_checkouts pc
 join public.orders o on o.id=pc.order_id and o.store_id=pc.store_id
 join public.deliveries d on d.order_id=o.id and d.store_id=o.store_id
 join public.couriers c on c.id=d.courier_id and c.active and c.fleet_type='propria'
 and (c.store_id=d.store_id or public.pitacco_courier_test_access(c.id,d.store_id))
 where pc.tracking_token=p_token and pc.expires_at>now() and tracking->>'order_id'=o.id::text and o.source='proprio' and o.status='accepted'
 and d.logistics_provider='loja' and d.status='retirada' and d.collected_at is not null
 and (d.batch_id is null or exists(select 1 from public.delivery_batches b where b.id=d.batch_id
  and b.store_id=d.store_id and b.courier_id=d.courier_id and b.departed_at is not null and b.completed_at is null))
 and not exists(select 1 from public.deliveries newer where newer.order_id=d.order_id and newer.store_id=d.store_id
  and newer.id<>d.id and newer.created_at>=d.created_at)
 and exists(select 1 from storage.objects f where f.bucket_id='courier-profile-photos' and f.name=c.user_id::text||'/profile.jpg')
 limit 1;
 return path;
end $f$;
revoke all on function public.pitacco_tracking_courier_photo_path(uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_tracking_courier_photo_path(uuid) to service_role;

notify pgrst,'reload schema';
commit;
