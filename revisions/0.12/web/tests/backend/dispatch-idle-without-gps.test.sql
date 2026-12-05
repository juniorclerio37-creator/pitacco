-- Synthetic fixtures in disposable CI only.
begin;
do $test$
declare s uuid; u uuid:=gen_random_uuid(); c uuid; o uuid; d uuid; ids uuid[]:='{}'; r uuid; i integer;
begin
 insert into public.stores(name,delivery_mode,dispatch_mode,max_orders_per_trip,latitude,longitude) values('Fixture GPS opcional','propria','automatico',3,-22.7,-43.45) returning id into s;
 insert into auth.users(id,email) values(u,'fixture-'||u||'@example.invalid');
 insert into public.profiles(id,email,role) values(u,'fixture-'||u||'@example.invalid','gestor') on conflict(id) do update set role='gestor';
 insert into public.store_members(store_id,user_id,role) values(s,u,'gestor');
 insert into pitacco_private.commercial_contracts(store_id,revision,plan_code,effective_from,terms,assigned_by)
 select s,v.revision,'free',(now() at time zone 'America/Sao_Paulo')::date-1,x,u from pitacco_private.plan_catalog_versions v cross join lateral jsonb_array_elements(v.plans) x where v.revision='2026-11-24-v4' and x->>'code'='free';
 insert into public.couriers(user_id,name,fleet_type,store_id,active,available) values(u,'Fixture courier','propria',s,true,true) returning id into c;
 perform set_config('request.jwt.claim.sub',u::text,true);
 perform set_config('request.jwt.claims',jsonb_build_object('sub',u,'role','authenticated')::text,true);
 for i in 1..3 loop
  insert into public.orders(store_id,channel,gross,status,source,preparation_status,receipt) values(s,'Delivery próprio',20,'accepted','proprio','ready','{}') returning id into o;
  insert into public.deliveries(store_id,order_id,customer_name,address,source,logistics_provider,status,deliver_by,latitude,longitude) values(s,o,'Fixture','Rua Exemplo 97','proprio','loja','pendente',now()+interval '1 hour',-22.71,-43.45) returning id into d;
  ids:=array_append(ids,d);
 end loop;
 assert not exists(select 1 from public.courier_positions where courier_id=c);
 r:=public.auto_assign_delivery(s);
 assert r is not null,'automatic idle without GPS';
 assert (select count(*)=1 from public.deliveries where courier_id=c and status='atribuida' and store_id=s);
 assert public.auto_assign_delivery(s) is null,'GPS-less route cannot auto-group';
 select array_agg(id order by id) into ids from public.deliveries where store_id=s and status='pendente';
 assert cardinality(ids)=2;
 assert public.assign_delivery_batch(s,c,ids)=r,'manual grouping without GPS';
 assert (select count(*)=3 from public.deliveries where batch_id=r);
end $test$;
rollback;
