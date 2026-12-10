begin;
do $test$
declare u uuid:=gen_random_uuid(); m uuid:=gen_random_uuid(); s uuid; result jsonb;
begin
 insert into auth.users(id,email) values(u,u::text||'@example.invalid'),(m,m::text||'@example.invalid');
 insert into pitacco_private.platform_owner(user_id,login_name_hash) values(u,sha256(convert_to('00000000001','UTF8')));
 insert into public.stores(name) values('Fixture diretório') returning id into s;
 insert into public.store_members(store_id,user_id,role) values(s,m,'gestor');
 perform set_config('request.jwt.claim.sub',m::text,true);
 begin perform public.pitacco_control_directory_metrics(array[s]);raise exception 'TEST unauthorized';exception when insufficient_privilege then null;end;
 perform set_config('request.jwt.claim.sub',u::text,true);
 result:=public.pitacco_control_directory_metrics(array[s]);
 assert jsonb_array_length(result)=1;
 assert result#>>'{0,store_id}'=s::text;
 assert result#>>'{0,orders_today}'='0';
 assert result#>'{0,due_at}'='null'::jsonb;
 assert not has_function_privilege('anon','public.pitacco_control_directory_metrics(uuid[])','execute');
end $test$;
rollback;
