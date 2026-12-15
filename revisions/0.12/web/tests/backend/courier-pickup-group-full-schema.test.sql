-- #399: integration on the complete repository migration baseline.
-- Synthetic records only; invoked after the existing backend regression suite.
begin;
set local statement_timeout='60s';
do $test$
declare
 s uuid; manager uuid:=gen_random_uuid(); u1 uuid:=gen_random_uuid(); u2 uuid:=gen_random_uuid();
 c1 uuid; c2 uuid; o uuid; d uuid; ids uuid[]:='{}'; b uuid; r uuid; i integer;
 req uuid:=gen_random_uuid(); first_order uuid; original_total numeric;
begin
 insert into public.stores(name,delivery_mode,dispatch_mode,max_orders_per_trip,latitude,longitude)
 values('CI queue return full schema','propria','automatico',3,-22.7,-43.45) returning id into s;
 insert into auth.users(id,email) values(manager,'manager-'||manager||'@example.invalid'),(u1,'courier-'||u1||'@example.invalid'),(u2,'courier-'||u2||'@example.invalid');
 insert into public.profiles(id,email,role) values
 (manager,'manager-'||manager||'@example.invalid','gestor'),
 (u1,'courier-'||u1||'@example.invalid','entregador'),
 (u2,'courier-'||u2||'@example.invalid','entregador')
 on conflict(id) do update set role=excluded.role;
 insert into public.store_members(store_id,user_id,role) values(s,manager,'gestor');
 insert into pitacco_private.commercial_contracts(store_id,revision,plan_code,effective_from,terms,assigned_by)
 select s,v.revision,'free',(now() at time zone 'America/Sao_Paulo')::date-1,x,manager
 from pitacco_private.plan_catalog_versions v cross join lateral jsonb_array_elements(v.plans) x
 where v.revision='2026-11-24-v4' and x->>'code'='free';
 insert into public.couriers(user_id,name,fleet_type,store_id,active,available)
 values(u1,'CI courier 1','propria',s,true,true) returning id into c1;
 insert into public.couriers(user_id,name,fleet_type,store_id,active,available)
 values(u2,'CI courier 2','propria',s,true,true) returning id into c2;
 insert into public.pitacco_courier_auth_state(user_id,store_id,must_change_password,credentials_issued_at)
 values(u1,s,false,now()-interval '1 minute'),(u2,s,false,now()-interval '1 minute');
 perform set_config('request.jwt.claim.sub',manager::text,true);
 perform set_config('request.jwt.claims',jsonb_build_object('sub',manager,'role','authenticated','aal','aal2')::text,true);
 for i in 1..3 loop
  insert into public.orders(store_id,channel,gross,status,source,preparation_status,receipt)
  values(s,'Delivery próprio',20,'accepted','proprio','ready','{"logistics":"loja","payment_method":"pix","payment_status":"paid"}') returning id into o;
  insert into public.deliveries(store_id,order_id,customer_name,address,source,logistics_provider,status,deliver_by,latitude,longitude)
  values(s,o,'CI fixture','Endereço sintético CI','proprio','loja','pendente',now()+interval '1 hour',-22.71,-43.45) returning id into d;
  ids:=array_append(ids,d);
  if i=1 then first_order:=o;end if;
 end loop;
 select sum(gross) into original_total from public.orders where store_id=s;
 b:=public.assign_delivery_batch(s,c1,ids);
 assert b is not null,'original batch';
 assert (select count(*)=3 from public.deliveries where id=any(ids) and courier_id=c1 and batch_id=b),'three assignments';
 perform set_config('request.jwt.claim.sub',u1::text,true);
 perform set_config('request.jwt.claims',jsonb_build_object('sub',u1,'role','authenticated','aal','aal2')::text,true);
 assert public.pitacco_courier_session_ready(),'courier session';
 assert exists(select 1 from public.pitacco_driver_queue_return_eligible() where delivery_id=ids[1]),'return eligible';
 assert public.pitacco_driver_return_to_queue(ids[1],c1,req),'return';
 assert public.pitacco_driver_return_to_queue(ids[1],c1,req),'idempotent retry';
 assert (select count(*)=2 from public.deliveries where id=any(ids[2:3]) and courier_id=c1 and batch_id=b),'siblings preserved';
 assert (select status='pendente' and courier_id is null and batch_id is null from public.deliveries where id=ids[1]),'returned pending';
 assert pitacco_private.courier_queue_return_blocked(ids[1],c1),'old courier excluded';
 perform set_config('request.jwt.claim.sub',manager::text,true);
 perform set_config('request.jwt.claims',jsonb_build_object('sub',manager,'role','authenticated','aal','aal2')::text,true);
 assert exists(select 1 from public.pitacco_merchant_queue_returns(s) where delivery_id=ids[1]),'merchant notice';
 begin
  perform public.dg_assign_route(ids[1],c1,true,false);
  raise exception 'blocked manual assignment accepted';
 exception when invalid_parameter_value then null;
 end;
 r:=public.auto_assign_delivery(s);
 assert r is not null,'real allocator found replacement';
 assert (select courier_id=c2 from public.deliveries where id=ids[1]),'assigned to second courier without GPS';
 assert not exists(select 1 from public.pitacco_merchant_queue_returns(s) where delivery_id=ids[1]),'notice cleared';
 perform set_config('request.jwt.claim.sub',u1::text,true);
 perform set_config('request.jwt.claims',jsonb_build_object('sub',u1,'role','authenticated','aal','aal2')::text,true);
 perform public.pitacco_driver_store_arrive_group(s,c1,ids[2:3]);
 assert (select count(*)=2 from public.pitacco_driver_store_arrival_snapshot()),'arrival group';
 assert not exists(select 1 from public.pitacco_driver_queue_return_eligible() where delivery_id=any(ids[2:3])),'post-arrival return disabled';
 begin
  perform public.pitacco_driver_depart_group(s,c1,ids[2:3]);
  raise exception 'departure accepted before collection';
 exception when raise_exception then if SQLERRM='departure accepted before collection' then raise;end if;
 end;
 perform public.pitacco_driver_collect(ids[2]);
 assert (select collected_at is not null from public.deliveries where id=ids[2]),'real collection';
 begin
  perform public.pitacco_driver_depart_group(s,c1,ids[2:3]);
  raise exception 'departure accepted after partial collection';
 exception when raise_exception then if SQLERRM='departure accepted after partial collection' then raise;end if;
 end;
 perform public.pitacco_driver_collect(ids[3]);
 perform public.pitacco_driver_depart_group(s,c1,ids[2:3]);
 assert (select count(*)=2 from public.deliveries where id=any(ids[2:3]) and status='retirada' and collected_at is not null),'real batch departure';
 assert (select departed_at is not null from public.delivery_batches where id=b),'departure evidence';
 assert (select sum(gross)=original_total from public.orders where store_id=s),'financial amount unchanged';
 assert (select count(*)=1 from public.operation_audit where order_id=first_order and action='courier_returned_to_queue'),'single return event';
end $test$;
rollback;
