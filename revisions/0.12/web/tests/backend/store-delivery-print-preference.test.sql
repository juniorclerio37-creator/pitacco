begin;
insert into auth.users(id,email) values ('f8100000-0000-0000-0000-000000000001','receipt-manager@example.invalid'),('f8100000-0000-0000-0000-000000000002','receipt-outsider@example.invalid');
insert into public.stores(id,name) values ('f8200000-0000-0000-0000-000000000001','Receipt fixture A'),('f8200000-0000-0000-0000-000000000002','Receipt fixture B');
insert into public.store_members(store_id,user_id,role) values ('f8200000-0000-0000-0000-000000000001','f8100000-0000-0000-0000-000000000001','gestor');
do $check$ begin assert not has_function_privilege('anon','public.pitacco_set_store_delivery_print(uuid,boolean)','execute'); assert not has_table_privilege('authenticated','pitacco_private.store_delivery_print_preferences','select');end $check$;
set local role authenticated;
select set_config('request.jwt.claim.sub','f8100000-0000-0000-0000-000000000001',true);
do $test$
declare a uuid:='f8200000-0000-0000-0000-000000000001';b uuid:='f8200000-0000-0000-0000-000000000002';
begin
 assert public.pitacco_store_delivery_print_status(a)=false;
 assert public.pitacco_set_store_delivery_print(a,true)=true;
 assert public.pitacco_store_delivery_print_status(a)=true;
 assert public.pitacco_set_store_delivery_print(a,false)=false;
 assert public.pitacco_store_delivery_print_status(a)=false;
 begin perform public.pitacco_set_store_delivery_print(a,null);raise exception 'NULL accepted';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_store_delivery_print_status(b);raise exception 'Cross-store read';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_set_store_delivery_print(b,true);raise exception 'Cross-store write';exception when insufficient_privilege then null;end;
 perform set_config('request.jwt.claim.sub','f8100000-0000-0000-0000-000000000002',true);
 begin perform public.pitacco_set_store_delivery_print(a,true);raise exception 'Unauthorized write';exception when insufficient_privilege then null;end;
end $test$;
rollback;
