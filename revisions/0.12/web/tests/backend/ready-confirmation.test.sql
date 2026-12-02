begin;
insert into auth.users(id,email) values
 ('d1010000-0000-0000-0000-000000000001','ready-manager@example.invalid'),
 ('d1010000-0000-0000-0000-000000000002','ready-other@example.invalid');
insert into public.stores(id,name) values
 ('d2010000-0000-0000-0000-000000000001','Loja Conferência'),
 ('d2010000-0000-0000-0000-000000000002','Outra Loja Conferência');
insert into public.store_members(store_id,user_id,role) values
 ('d2010000-0000-0000-0000-000000000001','d1010000-0000-0000-0000-000000000001','gestor'),
 ('d2010000-0000-0000-0000-000000000002','d1010000-0000-0000-0000-000000000002','gestor');
set local role authenticated;
select set_config('request.jwt.claim.sub','d1010000-0000-0000-0000-000000000001',true);
do $test$
declare s uuid:='d2010000-0000-0000-0000-000000000001'; other uuid:='d2010000-0000-0000-0000-000000000002';
begin
 assert public.pitacco_store_ready_confirmation(s) is false;
 assert public.pitacco_save_store_ready_confirmation(s,true) is true;
 assert public.pitacco_store_ready_confirmation(s) is true;
 begin
  perform public.pitacco_store_ready_confirmation(other);
  raise exception 'Cross-store read allowed';
 exception when insufficient_privilege then null; end;
 begin
  perform public.pitacco_save_store_ready_confirmation(other,true);
  raise exception 'Cross-store write allowed';
 exception when insufficient_privilege then null; end;
 begin
  update public.pitacco_ready_confirmation_settings set enabled=false where store_id=s;
  raise exception 'Direct write allowed';
 exception when insufficient_privilege then null; end;
 assert public.pitacco_save_store_ready_confirmation(s,false) is false;
 assert public.pitacco_store_ready_confirmation(s) is false;
end $test$;
select set_config('request.jwt.claim.sub','d1010000-0000-0000-0000-000000000002',true);
do $test$
begin
 assert public.pitacco_store_ready_confirmation('d2010000-0000-0000-0000-000000000002') is false;
end $test$;
set local role anon;
select set_config('request.jwt.claim.sub','',true);
do $test$
begin
 begin
  perform public.pitacco_store_ready_confirmation('d2010000-0000-0000-0000-000000000001');
  raise exception 'Anonymous access allowed';
 exception when insufficient_privilege then null; end;
end $test$;
rollback;
