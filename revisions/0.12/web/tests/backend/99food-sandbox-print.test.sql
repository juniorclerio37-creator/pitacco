-- Disposable fixture, no printer or provider calls.
begin;
do $test$
declare s uuid:=gen_random_uuid(); a uuid:=gen_random_uuid(); o uuid; q uuid:=gen_random_uuid(); j uuid; k uuid; old_o uuid; old_q uuid:=gen_random_uuid();
 r jsonb:='{"source":"99food","is_test":true,"test":true,"environment":"sandbox","provider_sandbox":true,"provider_status":100,"external_order_id":"9000000000000000001","display_number":"5","logistics":"loja","customer":"CI","payment":"CASH","payment_status":"pending","collect_on_delivery":true,"amount_to_collect":192.99,"subtotal":185,"discount":0,"delivery_fee_customer":1,"provider_service_fee":6.99,"total":192.99,"items":[{"name":"Item A","quantity":1,"unit_price":185,"modifiers":[]}]}'::jsonb;
begin
 insert into auth.users(id,email) values(a,'99food-print-ci@example.invalid');
 insert into public.stores(id,name) values(s,'99Food print CI');
 insert into public.print_sectors(store_id,sector,printer,width,copies,enabled,sources)
 values(s,'balcao','CI',80,1,true,array['99food']::text[]),(s,'ifood_only','CI',80,1,true,array['ifood']::text[]);
 insert into pitacco_private.food99_print_pilots(store_id,enabled,cutover_at) values(s,true,now()-interval '10 seconds');
 insert into public.orders(store_id,channel,source,status,preparation_status,gross,request_id,receipt,created_at)
 values(s,'99Food','99food','pending','preparing',192.99,old_q,r||'{"external_order_id":"9000000000000000002"}'::jsonb,now()-interval '1 day') returning id into old_o;
 insert into public.orders(store_id,channel,source,status,preparation_status,gross,request_id,receipt)
 values(s,'99Food','99food','pending','preparing',192.99,q,r) returning id into o;
 assert not exists(select 1 from public.print_jobs where order_id=o);
 j:=pitacco_private.food99_reserve_action(s,o,q,'9000000000000000001',a,'confirm',100);
 assert j is not null;
 assert pitacco_private.food99_record_action(j,'api_acknowledged',0);
 assert not exists(select 1 from public.print_jobs where order_id=o);
 assert pitacco_private.food99_commit_preparation(j,200);
 assert (select count(*)=1 from public.print_jobs where order_id=o and sector='balcao');
 assert not exists(select 1 from public.print_jobs where order_id=o and sector='ifood_only');
 assert not pitacco_private.food99_commit_preparation(j,200);
 assert (select count(*)=1 from public.print_jobs where order_id=o);
 k:=pitacco_private.food99_reserve_action(s,old_o,old_q,'9000000000000000002',a,'confirm',100);
 assert pitacco_private.food99_record_action(k,'api_acknowledged',0);
 assert pitacco_private.food99_commit_preparation(k,200);
 assert not exists(select 1 from public.print_jobs where order_id=old_o and pitacco_private.print_job_is_current(print_jobs));
end $test$;
rollback;
