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
drop policy if exists courier_photo_insert_own on storage.objects;
create policy courier_photo_insert_own on storage.objects for insert to authenticated
with check(bucket_id='courier-profile-photos' and name=(select auth.uid())::text||'/profile.jpg'
 and (select public.pitacco_courier_session_ready()) is true);
drop policy if exists courier_photo_update_own on storage.objects;
create policy courier_photo_update_own on storage.objects for update to authenticated
using(bucket_id='courier-profile-photos' and name=(select auth.uid())::text||'/profile.jpg'
 and (select public.pitacco_courier_session_ready()) is true)
with check(bucket_id='courier-profile-photos' and name=(select auth.uid())::text||'/profile.jpg'
 and (select public.pitacco_courier_session_ready()) is true);
drop policy if exists courier_photo_delete_own on storage.objects;
create policy courier_photo_delete_own on storage.objects for delete to authenticated
using(bucket_id='courier-profile-photos' and name=(select auth.uid())::text||'/profile.jpg'
 and (select public.pitacco_courier_session_ready()) is true);
-- Restrictive policies also prevent unrelated permissive policies from
-- accidentally opening this private bucket to anonymous/other users.
drop policy if exists courier_photo_isolation on storage.objects;
create policy courier_photo_isolation on storage.objects as restrictive for all to anon,authenticated
using(bucket_id<>'courier-profile-photos' or ((select auth.uid()) is not null
 and name=(select auth.uid())::text||'/profile.jpg' and (select public.pitacco_courier_session_ready()) is true))
with check(bucket_id<>'courier-profile-photos' or ((select auth.uid()) is not null
 and name=(select auth.uid())::text||'/profile.jpg' and (select public.pitacco_courier_session_ready()) is true));
commit;
