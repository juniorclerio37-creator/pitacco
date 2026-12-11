begin;
do $test$
declare s uuid:=gen_random_uuid(); other uuid:=gen_random_uuid(); actor uuid:=gen_random_uuid(); outsider uuid:=gen_random_uuid();
 q uuid:=gen_random_uuid(); o uuid; req uuid; v jsonb;
 r jsonb:='{"source":"99food","is_test":true,"test":true,"environment":"sandbox","provider_sandbox":true,"provider_status":100,"external_order_id":"9000000000000000001","external_order_number":"5","display_number":"5","customer":"Cliente sintético","logistics":"loja","payment":"CASH","payment_status":"pending","payment_on_delivery":true,"collect_on_delivery":true,"amount_to_collect":192.99,"change_for":200,"subtotal":185,"discount":0,"delivery_fee_customer":1,"provider_service_fee":6.99,"total":192.99,"items":[{"name":"Item A","quantity":1,"unit_price":185,"modifiers":[]}]}'::jsonb;
begin
 insert into auth.users(id,email) values(actor,'sandbox-queue@example.invalid'),(outsider,'sandbox-queue-outsider@example.invalid');
 insert into public.stores(id,name) values(s,'99Food request fixture'),(other,'Separate store');
 insert into public.store_members values(s,actor,'gestor'),(other,outsider,'gestor');
 insert into public.orders(store_id,channel,source,status,preparation_status,gross,request_id,receipt)
 values(s,'99Food','99food','pending','preparing',192.99,q,r) returning id into o;
 assert not has_table_privilege('authenticated','pitacco_private.food99_preparation_requests','INSERT');
 assert not has_function_privilege('authenticated','pitacco_private.food99_claim_preparation(uuid)','EXECUTE');
 assert not has_function_privilege('anon','public.pitacco_99food_request_preparation(uuid,text)','EXECUTE');
 perform set_config('request.jwt.claim.sub',actor::text,true);
 begin
  perform public.pitacco_99food_request_preparation(o,'confirm');
  raise exception 'DISABLED_PILOT_BYPASS';
 exception when insufficient_privilege then null;end;
 insert into pitacco_private.food99_preparation_pilots(store_id,enabled) values(s,true);
 perform set_config('request.jwt.claim.sub',outsider::text,true);
 begin
  perform public.pitacco_99food_request_preparation(o,'confirm');
  raise exception 'OTHER_STORE_BYPASS';
 exception when insufficient_privilege then null;end;
 perform set_config('request.jwt.claim.sub',actor::text,true);
 if pitacco_private.control_store_order_gate(s)->>'orders_blocked'='false' and pitacco_private.control_store_order_gate(s)->>'plan_access'='ready' then
  assert public.pitacco_99food_request_preparation(o,'confirm')->>'status'='queued';
  assert public.pitacco_99food_request_preparation(o,'confirm')->>'status'='queued';
  select id into req from pitacco_private.food99_preparation_requests where order_id=o and action='confirm';
 else
  begin
   perform public.pitacco_99food_request_preparation(o,'confirm');
   raise exception 'GATE_BYPASS';
  exception when raise_exception then if sqlerrm<>'Loja indisponível para operar pedidos' then raise;end if;end;
  -- Test worker claim independently when the commercial test store is not ready.
  insert into pitacco_private.food99_preparation_requests(order_id,store_id,actor_id,action) values(o,s,actor,'confirm') returning id into req;
 end if;
 assert req is not null;
 assert (select count(*)=1 from pitacco_private.food99_preparation_requests where order_id=o);
 assert (select status='pending' from public.orders where id=o);
 assert pitacco_private.food99_claim_preparation(other) is null;
 v:=pitacco_private.food99_claim_preparation(s);
 assert v->>'id'=req::text;
 assert pitacco_private.food99_claim_preparation(s) is null;
 assert not pitacco_private.food99_finish_preparation(req,'confirmed');
 assert pitacco_private.food99_finish_preparation(req,'review');
 assert pitacco_private.food99_claim_preparation(s) is null;
 assert (select status='pending' from public.orders where id=o);
end $test$;
rollback;
