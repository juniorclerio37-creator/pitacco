-- Isolated database fixture only; never execute on production.
-- Rehearse the V8 observed undiscounted customer total and duplicate request guard.
begin;
do $test$
declare
 s uuid:=gen_random_uuid();
 q uuid:=gen_random_uuid();
 o uuid;
 r jsonb:='{"source":"99food","is_test":true,"test":true,"environment":"sandbox","external_order_id":"9000000000000000001","external_order_number":"5","display_number":"5","customer":"Cliente sintético","logistics":"loja","payment":"CASH","payment_status":"pending","payment_on_delivery":true,"collect_on_delivery":true,"amount_to_collect":192.99,"change_for":200,"subtotal":185,"discount":0,"delivery_fee_customer":1,"provider_service_fee":6.99,"total":192.99,"items":[{"name":"Item A","quantity":1,"unit_price":42,"modifiers":[{"name":"Complemento A","quantity":1,"unit_price":5},{"name":"Complemento B","quantity":1,"unit_price":12}]},{"name":"Item B","quantity":1,"unit_price":47,"modifiers":[{"name":"Complemento A","quantity":1,"unit_price":5},{"name":"Complemento B","quantity":1,"unit_price":12}]},{"name":"Item C","quantity":1,"unit_price":45,"modifiers":[{"name":"Complemento A","quantity":1,"unit_price":5},{"name":"Complemento B","quantity":1,"unit_price":12}]}]}'::jsonb;
 pay jsonb;
begin
 insert into public.stores(id,name) values(s,'99Food isolated fixture');
 insert into public.orders(store_id,channel,gross,source,status,preparation_status,request_id,receipt)
 values(s,'99Food',192.99,'99food','pending','preparing',q,r) returning id into o;
 assert exists(select 1 from public.orders where id=o and store_id=s and source='99food' and status='pending' and gross=192.99 and receipt->>'is_test'='true' and receipt->>'display_number'='5' and receipt->>'external_order_id'='9000000000000000001');
 select pitacco_private.courier_payment_details(receipt,gross) into pay from public.orders where id=o;
 assert pay->>'state'='collect';
 assert (pay->>'amount')::numeric=192.99;
 assert (pay->>'change_due')::numeric=7.01;
 begin
  insert into public.orders(store_id,channel,gross,source,status,request_id,receipt)
  values(s,'99Food',192.99,'99food','pending',q,r);
  raise exception 'duplicate request unexpectedly inserted';
 exception when unique_violation then null;
 end;
 assert (select count(*)=1 from public.orders where store_id=s and request_id=q);
 raise notice '99FOOD_SYNTHETIC_ADMISSION_AND_DUPLICATE_GUARD_OK';
end $test$;
rollback;
