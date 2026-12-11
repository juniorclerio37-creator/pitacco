begin;
do $test$
declare s uuid:=gen_random_uuid(); actor uuid:=gen_random_uuid(); c uuid:=gen_random_uuid(); outsider uuid:=gen_random_uuid();
 q uuid:=gen_random_uuid(); o uuid:=gen_random_uuid(); d uuid:=gen_random_uuid(); j uuid;
 r jsonb:='{"source":"99food","is_test":true,"test":true,"environment":"sandbox","provider_sandbox":true,"provider_status":400,"external_order_id":"9000000000000000001","external_order_number":"5","display_number":"5","customer":"Cliente sintético","logistics":"loja","payment":"CASH","payment_status":"pending","payment_on_delivery":true,"collect_on_delivery":true,"amount_to_collect":192.99,"change_for":200,"subtotal":185,"discount":0,"delivery_fee_customer":1,"provider_service_fee":6.99,"total":192.99,"items":[{"name":"Item A","quantity":1,"unit_price":185,"modifiers":[]}]}'::jsonb;
begin
 insert into auth.users(id,email) values(actor,'99food-code-ci@example.invalid'),(outsider,'99food-code-other@example.invalid');
 insert into public.stores(id,name) values(s,'99Food delivery proof fixture');
 insert into public.couriers(id,user_id,name,fleet_type,store_id,active,available) values(c,actor,'Courier CI','propria',s,true,true);
 insert into public.orders(id,store_id,channel,source,status,preparation_status,gross,request_id,receipt)
 values(o,s,'99Food','99food','accepted','ready',192.99,q,r);
 insert into public.deliveries(id,store_id,order_id,courier_id,customer_name,address,status,source,logistics_provider,collected_at,arrived_at)
 values(d,s,o,c,'CI','Endereço CI','retirada','99food','loja',now()-interval '5 minutes',now()-interval '1 minute');
 assert not has_function_privilege('authenticated','pitacco_private.food99_commit_delivery_code(uuid,uuid,integer)','EXECUTE');
 begin
  update public.deliveries set status='entregue',delivery_code_verified_at=now() where id=d;
  raise exception 'FAKE_PIN_BYPASS';
 exception when check_violation then null;end;
 begin
  perform pitacco_private.food99_reserve_delivery_code(s,o,q,r->>'external_order_id',actor,d,400);
  raise exception 'PAYMENT_BYPASS';
 exception when raise_exception then if sqlerrm<>'99FOOD_PAYMENT_NOT_CONFIRMED' then raise;end if;end;
 update public.orders set receipt=receipt||jsonb_build_object('courier_collection',jsonb_build_object('received',true,'courier_id',c,'amount',192.99,'method','CASH','received_at',now())) where id=o;
 begin
  perform pitacco_private.food99_reserve_delivery_code(s,o,q,r->>'external_order_id',outsider,d,400);
  raise exception 'COURIER_SCOPE_BYPASS';
 exception when raise_exception then if sqlerrm<>'99FOOD_COURIER_SCOPE' then raise;end if;end;
 j:=pitacco_private.food99_reserve_delivery_code(s,o,q,r->>'external_order_id',actor,d,400);
 assert j is not null;
 assert pitacco_private.food99_reserve_delivery_code(s,o,q,r->>'external_order_id',actor,d,400) is null;
 assert not pitacco_private.food99_commit_delivery_code(j,d,600);
 assert not pitacco_private.food99_record_invalid_code(j,12040,600);
 assert not pitacco_private.food99_record_invalid_code(j,123,400);
 assert pitacco_private.food99_record_invalid_code(j,12040,400);
 assert (select count(*)=1 from pitacco_private.food99_action_journal where order_id=o and state='invalid_code');
 j:=pitacco_private.food99_reserve_delivery_code(s,o,q,r->>'external_order_id',actor,d,400);
 assert j is not null;
 assert pitacco_private.food99_record_action(j,'api_acknowledged',0);
 assert not pitacco_private.food99_commit_delivery_code(j,d,500);
 assert pitacco_private.food99_commit_delivery_code(j,d,600);
 assert (select status='entregue' and delivery_code_verified_at is not null from public.deliveries where id=d);
 assert (select preparation_status='completed' and receipt->>'provider_status'='600' from public.orders where id=o);
 assert (select count(*)=1 from pitacco_private.food99_delivery_proofs where delivery_id=d);
 assert not pitacco_private.food99_commit_delivery_code(j,d,600);
end $test$;
rollback;
