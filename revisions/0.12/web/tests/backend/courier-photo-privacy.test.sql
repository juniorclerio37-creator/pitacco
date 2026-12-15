-- Disposable full-schema CI. The Storage tables are the existing test doubles;
-- RLS executes in PostgreSQL, not the real Storage HTTP gateway.
begin;
grant select,insert,update,delete on storage.objects to anon,authenticated,service_role;
create policy photo_ci_unrelated_policy on storage.objects for all to anon,authenticated using(true) with check(true);
insert into auth.users(id,email) values
 ('aa000000-0000-4000-8000-000000000001','photo-ci-owner@example.invalid'),
 ('aa000000-0000-4000-8000-000000000002','photo-ci-other@example.invalid');
insert into public.profiles(id,email,role) values
 ('aa000000-0000-4000-8000-000000000001','photo-ci-owner@example.invalid','entregador'),
 ('aa000000-0000-4000-8000-000000000002','photo-ci-other@example.invalid','entregador')
 on conflict(id) do update set role=excluded.role;
insert into public.stores(id,name,delivery_mode) values
 ('aa000000-0000-4000-8000-000000000003','Photo fixture','propria');
insert into pitacco_private.commercial_contracts(store_id,revision,plan_code,effective_from,terms,assigned_by)
select 'aa000000-0000-4000-8000-000000000003'::uuid,v.revision,'free',(now() at time zone 'America/Sao_Paulo')::date-1,x,'aa000000-0000-4000-8000-000000000001'::uuid
from pitacco_private.plan_catalog_versions v cross join lateral jsonb_array_elements(v.plans) x
where v.revision='2026-11-24-v4' and x->>'code'='free';
insert into public.couriers(id,user_id,name,fleet_type,store_id,active,available)
values ('aa000000-0000-4000-8000-000000000004','aa000000-0000-4000-8000-000000000001','Photo fixture','propria','aa000000-0000-4000-8000-000000000003',true,true);
insert into public.pitacco_courier_auth_state(user_id,store_id,must_change_password,credentials_issued_at)
values ('aa000000-0000-4000-8000-000000000001','aa000000-0000-4000-8000-000000000003',false,now()-interval '1 minute');
insert into public.orders(id,store_id,channel,gross,source,status,preparation_status,receipt)
values ('aa000000-0000-4000-8000-000000000005','aa000000-0000-4000-8000-000000000003','Delivery próprio',20,'proprio','accepted','ready','{"logistics":"loja"}');
insert into public.public_checkouts(order_id,store_id,request_id,payload,phone,tracking_token,expires_at)
values ('aa000000-0000-4000-8000-000000000005','aa000000-0000-4000-8000-000000000003','aa000000-0000-4000-8000-000000000006','{"fulfillment":"delivery","customer":"CI"}','21999999999','aa000000-0000-4000-8000-000000000007',now()+interval '1 hour');
insert into public.deliveries(id,store_id,order_id,courier_id,customer_name,address,status,logistics_provider,collected_at)
values ('aa000000-0000-4000-8000-000000000008','aa000000-0000-4000-8000-000000000003','aa000000-0000-4000-8000-000000000005','aa000000-0000-4000-8000-000000000004','CI','CI address','atribuida','loja',null);
insert into storage.objects(bucket_id,name) values
 ('courier-profile-photos','aa000000-0000-4000-8000-000000000001/profile.jpg'),
 ('courier-profile-photos','aa000000-0000-4000-8000-000000000002/profile.jpg'),
 ('ci-unrelated-bucket','fixture.jpg');
set local role anon;
select set_config('request.jwt.claim.sub','',true);
do $$begin
 assert (select count(*) from storage.objects where bucket_id='courier-profile-photos')=0,'anonymous read blocked';
 assert (select count(*) from storage.objects where bucket_id='ci-unrelated-bucket')=1,'unrelated bucket unchanged';
 assert not has_function_privilege('anon','public.pitacco_tracking_courier_photo_path(uuid)','EXECUTE');
end$$;
reset role;
set local role authenticated;
select set_config('request.jwt.claim.sub','aa000000-0000-4000-8000-000000000001',true);
select set_config('request.jwt.claims','{"role":"authenticated","aal":"aal2"}',true);
do $$declare n int;begin
 assert public.pitacco_courier_session_ready(),'authorized courier fixture';
 assert (select count(*) from storage.objects where bucket_id='courier-profile-photos')=1,'only owner read';
 begin insert into storage.objects(bucket_id,name) values('courier-profile-photos','aa000000-0000-4000-8000-000000000001/profile.jpg');raise exception 'direct insert allowed';exception when insufficient_privilege then null;end;
 update storage.objects set name=name where bucket_id='courier-profile-photos';get diagnostics n=row_count;assert n=0,'direct update blocked';
 delete from storage.objects where bucket_id='courier-profile-photos' and name like 'aa000000-0000-4000-8000-000000000002/%';get diagnostics n=row_count;assert n=0,'other photo delete blocked';
 assert not has_function_privilege('authenticated','public.pitacco_reserve_courier_photo_upload(uuid)','EXECUTE');
end$$;
select set_config('request.jwt.claim.sub','aa000000-0000-4000-8000-000000000002',true);
do $$begin assert (select count(*) from storage.objects where bucket_id='courier-profile-photos')=0,'unregistered caller cannot read even own path';end$$;
reset role;
set local role service_role;
do $$begin
 assert public.pitacco_reserve_courier_photo_upload('aa000000-0000-4000-8000-000000000001');
 assert not public.pitacco_reserve_courier_photo_upload('aa000000-0000-4000-8000-000000000001'),'cooldown';
 assert not public.pitacco_reserve_courier_photo_upload('aa000000-0000-4000-8000-000000000002');
 assert public.pitacco_tracking_courier_photo_path('aa000000-0000-4000-8000-000000000007') is null,'no photo before departure';
 assert public.pitacco_tracking_courier_photo_path('aa000000-0000-4000-8000-000000000099') is null,'wrong token';
end$$;
reset role;
update public.deliveries set status='retirada',collected_at=now() where id='aa000000-0000-4000-8000-000000000008';
set local role service_role;
do $$begin
 assert public.pitacco_tracking_courier_photo_path('aa000000-0000-4000-8000-000000000007')='aa000000-0000-4000-8000-000000000001/profile.jpg','authorized active customer';
end$$;
reset role;
update public.public_checkouts set expires_at=now()-interval '1 second' where tracking_token='aa000000-0000-4000-8000-000000000007';
set local role service_role;
do $$begin assert public.pitacco_tracking_courier_photo_path('aa000000-0000-4000-8000-000000000007') is null,'expired token';end$$;
reset role;
update public.public_checkouts set expires_at=now()+interval '1 hour' where tracking_token='aa000000-0000-4000-8000-000000000007';
update public.deliveries set status='entregue',arrived_at=now(),delivery_code_verified_at=now() where id='aa000000-0000-4000-8000-000000000008';
set local role service_role;
do $$begin assert public.pitacco_tracking_courier_photo_path('aa000000-0000-4000-8000-000000000007') is null,'no photo after completion';end$$;
reset role;
set local role authenticated;
select set_config('request.jwt.claim.sub','aa000000-0000-4000-8000-000000000001',true);
do $$declare n int;begin delete from storage.objects where bucket_id='courier-profile-photos';get diagnostics n=row_count;assert n=1,'owner can remove only own photo';end$$;
reset role;
rollback;
