-- Synthetic rollback-only proof, never calls 99Food or uses a live store.
begin;
do $test$
declare s uuid:=gen_random_uuid(); actor uuid:=gen_random_uuid(); o uuid; old_order uuid; own_order uuid;
 q uuid:=gen_random_uuid(); req uuid; j uuid; v jsonb;
 r jsonb:='{"source":"99food","is_test":true,"test":true,"environment":"sandbox","provider_sandbox":true,"provider_status":100,"external_order_id":"9000000000000000001","external_order_number":"5","display_number":"5","provider_admission_origin":"authenticated_webhook","customer":"Cliente sintético","logistics":"loja","payment":"CASH","payment_status":"pending","payment_on_delivery":true,"collect_on_delivery":true,"amount_to_collect":192.99,"change_for":200,"subtotal":185,"discount":0,"delivery_fee_customer":1,"provider_service_fee":6.99,"total":192.99,"items":[{"name":"Item A","quantity":1,"unit_price":185,"modifiers":[]}]}';
begin
 insert into auth.users(id,email) values(actor,'sandbox-merchant-cancel@example.invalid');
 insert into public.stores(id,name) values(s,'99Food merchant cancel fixture');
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
 perform set_config('request.jwt.claim.sub',actor::text,true);
 assert not has_function_privilege('anon','public.pitacco_99food_request_cancel(uuid,integer,text)','EXECUTE');
 assert not has_function_privilege('authenticated','pitacco_private.food99_commit_merchant_cancel(uuid,integer)','EXECUTE');
 assert jsonb_array_length(public.pitacco_99food_cancel_reasons(o))=12;
 assert (select array_agg(reason_id order by reason_id) from pitacco_private.food99_cancel_reason_catalog where enabled)=array[1010,1020,1030,1040,1050,1060,1070,1071,1072,1073,1074,1080];
 assert (select array_agg(reason_id order by reason_id) from pitacco_private.food99_cancel_reason_catalog where own_delivery_only)=array[1060,1071,1072];
 assert (select label='Item esgotado' from pitacco_private.food99_cancel_reason_catalog where reason_id=1010);
 assert (select label='Outro motivo' from pitacco_private.food99_cancel_reason_catalog where reason_id=1080);
 begin
  perform public.pitacco_99food_request_cancel(o,9999,null);
  raise exception 'UNKNOWN_REASON_BYPASS';
 exception when invalid_parameter_value then null;end;
 update pitacco_private.food99_cancel_reason_catalog set enabled=false where reason_id=1010;
 assert jsonb_array_length(public.pitacco_99food_cancel_reasons(o))=11;
 begin
  perform public.pitacco_99food_request_cancel(o,1010,null);
  raise exception 'DISABLED_REASON_BYPASS';
 exception when invalid_parameter_value then null;end;
 update pitacco_private.food99_cancel_reason_catalog set enabled=true where reason_id=1010;
 begin
  perform public.pitacco_99food_request_cancel(o,1080,null);
  raise exception 'MISSING_DESCRIPTION_BYPASS';
 exception when invalid_parameter_value then null;end;
 assert public.pitacco_99food_request_cancel(o,1080,'Motivo de teste')->>'status'='queued';
 assert public.pitacco_99food_request_cancel(o,1080,'Motivo de teste')->>'status'='queued';
 select id into req from pitacco_private.food99_preparation_requests where order_id=o and action='cancel';
 assert (select count(*)=1 from pitacco_private.food99_preparation_requests where order_id=o);
 update public.acceptance_settings set mode='automatic' where store_id=s and source='99food';
 assert pitacco_private.food99_enqueue_automatic(s) is null;
 begin
  perform public.pitacco_99food_request_preparation(o,'confirm');
  raise exception 'CANCEL_QUEUE_BYPASS';
 exception when raise_exception then if sqlerrm<>'Cancelamento pendente. Confira antes de prosseguir' then raise;end if;end;
 v:=pitacco_private.food99_claim_preparation(s);
 assert v->>'id'=req::text and v->>'cancel_reason_id'='1080' and v->>'cancel_reason'='Motivo de teste';
 j:=pitacco_private.food99_reserve_action(s,o,q,r->>'external_order_id',actor,'cancel',100);
 assert j is not null;
 assert not pitacco_private.food99_commit_merchant_cancel(j,922);
 assert pitacco_private.food99_record_action(j,'api_acknowledged',0,922);
 assert not pitacco_private.food99_commit_merchant_cancel(j,600);
 assert pitacco_private.food99_commit_merchant_cancel(j,922);
 assert pitacco_private.food99_finish_preparation(req,'confirmed');
 assert (select status='cancelled' and receipt->'provider_status'='922'::jsonb from public.orders where id=o);
 assert (select journal_id=j and inbox_id is null from pitacco_private.food99_cancellation_proofs where order_id=o);
 assert not pitacco_private.food99_commit_merchant_cancel(j,922);
 assert not exists(select 1 from public.deliveries where order_id=o);
end $test$;
rollback;
