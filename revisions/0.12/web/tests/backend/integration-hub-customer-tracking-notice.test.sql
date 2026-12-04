-- Run on disposable database after the staged partner projection and notice SQL.
begin;
insert into auth.users(id,email,email_confirmed_at) values('10000000-0000-0000-0000-000000000491','tracking-issue-manager@example.invalid',now());
insert into public.stores(id,name) values ('20000000-0000-0000-0000-000000000491','Tracking issue fixture');
insert into public.store_members(store_id,user_id,role) values('20000000-0000-0000-0000-000000000491','10000000-0000-0000-0000-000000000491','gestor');
select set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000491',true);
select public.pitacco_merchant_confirm_plan_change('20000000-0000-0000-0000-000000000491','free','2026-11-24-v4');
select set_config('request.jwt.claim.sub','',true);
insert into public.orders(id,store_id,channel,gross,source,status) values
 ('40000000-0000-0000-0000-000000000491','20000000-0000-0000-0000-000000000491','Delivery próprio',20,'proprio','accepted'),
 ('40000000-0000-0000-0000-000000000492','20000000-0000-0000-0000-000000000491','Delivery próprio',20,'proprio','accepted');
insert into public.public_checkouts(order_id,store_id,request_id,payload,phone,tracking_token) values
 ('40000000-0000-0000-0000-000000000491','20000000-0000-0000-0000-000000000491','50000000-0000-0000-0000-000000000491','{"fulfillment":"delivery"}','21999999999','60000000-0000-0000-0000-000000000491'),
 ('40000000-0000-0000-0000-000000000492','20000000-0000-0000-0000-000000000491','50000000-0000-0000-0000-000000000492','{"fulfillment":"pickup"}','21999999999','60000000-0000-0000-0000-000000000492');
insert into pitacco_private.integration_partner_order_card(order_id,store_id,provider,state,occurrence,driver_name,verified_at) values
 ('40000000-0000-0000-0000-000000000491','20000000-0000-0000-0000-000000000491','uber-direct','attention','return_in_progress','Private Driver',now()),
 ('40000000-0000-0000-0000-000000000492','20000000-0000-0000-0000-000000000491','uber-direct','attention','return_reported','Private Driver',now());
set local role anon;
do $test$ declare j jsonb;
begin
 j:=public.pitacco_track_public_order('60000000-0000-0000-0000-000000000491');
 assert j->>'partner_delivery_notice'='delivery_issue';
 assert j->>'status'='accepted';
 assert position('Private Driver' in j::text)=0 and position('return_in_progress' in j::text)=0;
 assert public.pitacco_track_public_order('60000000-0000-0000-0000-000000000492')->>'partner_delivery_notice' is null;
 assert public.pitacco_track_public_order('60000000-0000-0000-0000-000000000493') is null;
end $test$;
reset role;
-- Inspect grants from the test administrator, not the anonymous role.
do $test$ begin
 assert not has_function_privilege('anon','pitacco_private.public_partner_delivery_notice(uuid,uuid)','execute');
end $test$;
update pitacco_private.integration_partner_order_card set state='in_delivery',occurrence=null where order_id='40000000-0000-0000-0000-000000000491';
set local role anon;
do $test$ begin
 assert public.pitacco_track_public_order('60000000-0000-0000-0000-000000000491')->>'partner_delivery_notice' is null;
end $test$;
rollback;
