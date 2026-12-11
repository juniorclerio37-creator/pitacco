-- Synthetic rollback-only proof, never calls 99Food or uses a live store.
begin;
do $test$
declare s uuid:=gen_random_uuid(); actor uuid:=gen_random_uuid(); o uuid; old_order uuid; own_order uuid;
 q uuid:=gen_random_uuid(); req uuid; j uuid; v jsonb;
 r jsonb:='{"source":"99food","is_test":true,"test":true,"environment":"sandbox","provider_sandbox":true,"provider_status":100,"external_order_id":"9000000000000000001","external_order_number":"5","display_number":"5","provider_admission_origin":"authenticated_webhook","customer":"Cliente sintético","logistics":"loja","payment":"CASH","payment_status":"pending","payment_on_delivery":true,"collect_on_delivery":true,"amount_to_collect":192.99,"change_for":200,"subtotal":185,"discount":0,"delivery_fee_customer":1,"provider_service_fee":6.99,"total":192.99,"items":[{"name":"Item A","quantity":1,"unit_price":185,"modifiers":[]}]}';
begin
 insert into auth.users(id,email) values(actor,'sandbox-auto-99food@example.invalid');
 insert into public.stores(id,name) values(s,'99Food auto fixture');
 insert into public.store_members(store_id,user_id,role) values(s,actor,'gestor');
 insert into pitacco_private.commercial_contracts(store_id,revision,plan_code,effective_from,terms,assigned_by)
 select s,v.revision,'free',(now() at time zone 'America/Sao_Paulo')::date-1,x,actor from pitacco_private.plan_catalog_versions v
 cross join lateral jsonb_array_elements(v.plans) x where v.revision='2026-11-24-v4' and x->>'code'='free';
 assert pitacco_private.control_store_order_gate(s)->>'plan_access'='ready';
 insert into public.orders(store_id,channel,source,status,preparation_status,gross,request_id,receipt)
 values(s,'99Food','99food','pending','preparing',192.99,q,r) returning id into o;
 insert into pitacco_private.food99_intake_results(store_id,inbox_id,disposition,order_id) values(s,1,'admitted',o);
 insert into pitacco_private.food99_preparation_pilots(store_id,enabled) values(s,true);
 insert into public.acceptance_settings(store_id,source,mode,enabled) values(s,'99food','manual',true)
 on conflict(store_id,source) do update set mode='manual',enabled=true;
 assert not pitacco_private.food99_auto_policy(s);
 assert pitacco_private.food99_enqueue_automatic(s) is null;
 assert not has_function_privilege('authenticated','pitacco_private.food99_enqueue_automatic(uuid)','EXECUTE');
 update public.acceptance_settings set mode='automatic' where store_id=s and source='99food';
 assert pitacco_private.food99_auto_policy(s);
 assert pitacco_private.control_store_order_gate(s)->>'orders_blocked'='false';
 req:=pitacco_private.food99_enqueue_automatic(s);
 assert req is not null;
 assert pitacco_private.food99_enqueue_automatic(s) is null;
 assert (select actor_id is null and state='queued' from pitacco_private.food99_preparation_requests where id=req);
 assert (select status='pending' from public.orders where id=o);
 update public.acceptance_settings set mode='manual' where store_id=s and source='99food';
 assert pitacco_private.food99_claim_preparation(s) is null;
 begin
  perform pitacco_private.food99_reserve_action(s,o,q,r->>'external_order_id',null,'confirm',100);
  raise exception 'AUTO_POLICY_BYPASS';
 exception when insufficient_privilege then null;end;
 update public.acceptance_settings set mode='automatic' where store_id=s and source='99food';
 v:=pitacco_private.food99_claim_preparation(s);
 assert v->>'id'=req::text and v->'actor_id'='null'::jsonb;
 j:=pitacco_private.food99_reserve_action(s,o,q,r->>'external_order_id',null,'confirm',100);
 assert j is not null;
 assert pitacco_private.food99_record_action(j,'api_acknowledged',0,200);
 -- A confirmed remote action is committed even if the switch changes later.
 update public.acceptance_settings set mode='manual' where store_id=s and source='99food';
 assert pitacco_private.food99_commit_preparation(j,200);
 assert pitacco_private.food99_finish_preparation(req,'confirmed');
 assert (select status='accepted' and preparation_status='preparing' and receipt->'provider_status'='200'::jsonb from public.orders where id=o);
 assert (select actor_id is null and state='committed' from pitacco_private.food99_action_journal where id=j);
end $test$;
rollback;
