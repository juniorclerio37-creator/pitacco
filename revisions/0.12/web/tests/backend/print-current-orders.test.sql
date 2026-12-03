begin;
insert into public.stores(id,name) values ('f1000000-0000-0000-0000-000000000141','Print current only');
insert into public.print_sectors(store_id,sector,printer,width,copies,enabled)
 values ('f1000000-0000-0000-0000-000000000141','balcao','Thermal',80,1,true);
do $test$
declare
 s uuid:='f1000000-0000-0000-0000-000000000141';
 oid uuid;
 j public.print_jobs;
begin
 insert into public.orders(store_id,channel,gross,source,status,preparation_status,receipt,accepted_at)
 values(s,'Delivery próprio',20,'proprio','accepted','preparing','{}',now()) returning id into oid;
 j:=jsonb_populate_record(null::public.print_jobs,jsonb_build_object('store_id',s,'order_id',oid,'sector','balcao','created_at',now(),'request_id','00000000-0000-0000-0000-000000000000'));
 assert pitacco_private.print_job_is_current(j),'fresh accepted order should print';
 update public.orders set preparation_status='completed' where id=oid;
 assert not pitacco_private.print_job_is_current(j),'completed order must never replay automatically';
 update public.orders set receipt='{"merchant_sale_mode":"balcao","point_of_sale":true}' where id=oid;
 assert pitacco_private.print_job_is_current(j),'immediate paid counter sale should print';
 update public.orders set created_at=now()-interval '1 day',accepted_at=now()-interval '1 day' where id=oid;
 assert not pitacco_private.print_job_is_current(j),'yesterday counter sale cannot print';
 update public.orders set preparation_status='preparing',receipt='{}' where id=oid;
 assert not pitacco_private.print_job_is_current(j),'old active order must require manual reprint';
 j.request_id:=gen_random_uuid();
 assert pitacco_private.print_job_is_current(j),'explicit reprint is not blocked by order age';
 j.request_id:='00000000-0000-0000-0000-000000000000';
 update public.orders set created_at=now(),accepted_at=now(),status='cancelled' where id=oid;
 assert not pitacco_private.print_job_is_current(j),'cancelled order must not print';
 update public.orders set status='accepted' where id=oid;
 j.created_at:=now()-interval '3 hours';
 assert not pitacco_private.print_job_is_current(j),'stale print job must not print even when order is current';
 j.created_at:=now();
 update public.print_sectors set enabled=false where store_id=s and sector='balcao';
 assert not pitacco_private.print_job_is_current(j),'disabled printer must not receive old automatic work';
end $test$;
rollback;
