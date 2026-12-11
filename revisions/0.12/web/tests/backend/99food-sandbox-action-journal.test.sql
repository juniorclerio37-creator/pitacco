-- Disposable CI only; no network or persistent test orders.
begin;
do $test$
declare s uuid:=gen_random_uuid(); other uuid:=gen_random_uuid(); actor uuid:=gen_random_uuid();
 q uuid:=gen_random_uuid(); o uuid; o2 uuid; q2 uuid:=gen_random_uuid(); a uuid; b uuid; c uuid;
 r jsonb:='{"source":"99food","is_test":true,"test":true,"environment":"sandbox","provider_sandbox":true,"provider_status":100,"external_order_id":"9000000000000000001","external_order_number":"5","display_number":"5","customer":"Cliente sintético","logistics":"loja","payment":"CASH","payment_status":"pending","payment_on_delivery":true,"collect_on_delivery":true,"amount_to_collect":192.99,"change_for":200,"subtotal":185,"discount":0,"delivery_fee_customer":1,"provider_service_fee":6.99,"total":192.99,"items":[{"name":"Item A","quantity":1,"unit_price":185,"modifiers":[]}]}'::jsonb;
begin
 insert into auth.users(id,email) values(actor,'sandbox-journal@example.invalid');
 insert into public.stores(id,name) values(s,'99Food journal fixture'),(other,'Separate store');
 insert into public.orders(store_id,channel,source,status,preparation_status,gross,request_id,receipt)
 values(s,'99Food','99food','pending','preparing',192.99,q,r) returning id into o;
 assert not has_table_privilege('authenticated','pitacco_private.food99_action_journal','SELECT');
 assert not has_table_privilege('service_role','pitacco_private.food99_action_journal','INSERT');
 assert not has_function_privilege('authenticated','pitacco_private.food99_reserve_action(uuid,uuid,uuid,text,uuid,text,integer)','EXECUTE');
 assert not has_function_privilege('anon','pitacco_private.food99_commit_preparation(uuid,integer)','EXECUTE');
 begin
  perform pitacco_private.food99_reserve_action(other,o,q,r->>'external_order_id',actor,'confirm',100);
  raise exception 'WRONG_STORE_NOT_REJECTED';
 exception when raise_exception then
  if sqlerrm<>'99FOOD_SCOPE_MISMATCH' then raise; end if;
 end;
 a:=pitacco_private.food99_reserve_action(s,o,q,r->>'external_order_id',actor,'confirm',100);
 assert a is not null;
 assert pitacco_private.food99_reserve_action(s,o,q,r->>'external_order_id',actor,'confirm',100) is null;
 assert not pitacco_private.food99_commit_preparation(a,200);
 assert (select status='pending' from public.orders where id=o);
 assert not pitacco_private.food99_record_action(a,'api_acknowledged',1);
 assert pitacco_private.food99_record_action(a,'api_acknowledged',0);
 assert not pitacco_private.food99_commit_preparation(a,400);
 assert pitacco_private.food99_commit_preparation(a,200);
 assert (select status='accepted' and preparation_status='preparing' and receipt->>'provider_status'='200' from public.orders where id=o);
 assert not pitacco_private.food99_commit_preparation(a,200);
 b:=pitacco_private.food99_reserve_action(s,o,q,r->>'external_order_id',actor,'ready',200);
 assert b is not null;
 assert pitacco_private.food99_record_action(b,'api_acknowledged',0);
 assert not pitacco_private.food99_commit_preparation(b,200);
 assert pitacco_private.food99_commit_preparation(b,400);
 assert (select preparation_status='ready' and receipt->>'provider_status'='400' from public.orders where id=o);
 assert (select count(*)=2 from pitacco_private.food99_action_journal where order_id=o and state='committed');
 assert (select count(*)=2 from public.operation_audit where order_id=o and action in ('99food_sandbox_confirm','99food_sandbox_ready'));
 -- An unknown verification outcome does not release a retry or conclude a delivery.
 c:=pitacco_private.food99_reserve_action(s,o,q,r->>'external_order_id',actor,'verify_code',400);
 assert c is not null;
 assert pitacco_private.food99_record_action(c,'unconfirmed');
 assert pitacco_private.food99_reserve_action(s,o,q,r->>'external_order_id',actor,'verify_code',400) is null;
 assert not pitacco_private.food99_commit_preparation(c,600);
 assert (select preparation_status='ready' from public.orders where id=o);
 -- Another provider and an ordinary unverified order cannot be reserved.
 insert into public.orders(store_id,channel,source,status,preparation_status,gross,request_id,receipt)
 values(s,'99Food','99food','pending','preparing',192.99,q2,r||'{"external_order_id":"9000000000000000002","provider_sandbox":false}'::jsonb) returning id into o2;
 begin
  perform pitacco_private.food99_reserve_action(s,o2,q2,'9000000000000000002',actor,'confirm',100);
  raise exception 'NON_SANDBOX_NOT_REJECTED';
 exception when raise_exception then
  if sqlerrm<>'99FOOD_SCOPE_MISMATCH' then raise; end if;
 end;
 raise notice '99FOOD_DURABLE_JOURNAL_SCOPE_AND_PREPARATION_OK';
end $test$;
rollback;
