-- Production-only PIN gate: prepaid orders require no courier collection.
-- COD still requires the existing declared payment for this courier.
begin;
create or replace function pitacco_private.food99_prod_payment_ready(p_receipt jsonb,p_total numeric,p_courier uuid)
returns boolean language sql immutable set search_path='' as $payment$
 select coalesce(pitacco_private.courier_payment_details(p_receipt,p_total)->>'state'='paid'
 and ((p_receipt->>'payment' in ('PIX','ONLINE')
 and p_receipt->>'payment_status'='paid'
 and p_receipt->'payment_on_delivery'='false'::jsonb
 and p_receipt->'collect_on_delivery'='false'::jsonb
 and p_receipt->'amount_to_collect'='0'::jsonb
 and not (p_receipt ? 'courier_collection'))
 or (p_receipt->>'payment' in ('CASH','card_on_delivery')
 and p_receipt->'payment_on_delivery'='true'::jsonb
 and p_receipt->'collect_on_delivery'='true'::jsonb
 and pitacco_private.courier_payment_details(p_receipt,p_total)->>'received_by_courier'='true'
 and p_receipt->'courier_collection'->>'courier_id'=p_courier::text)),false)
$payment$;
revoke all on function pitacco_private.food99_prod_payment_ready(jsonb,numeric,uuid) from public,anon,authenticated,service_role;
do $patch$
declare f text;
 old_eligible text:=$old$pitacco_private.courier_payment_details(o.receipt,o.gross)->>'state'='paid'
 and pitacco_private.courier_payment_details(o.receipt,o.gross)->>'received_by_courier'='true'
 and o.receipt->'courier_collection'->>'courier_id'=d.courier_id::text$old$;
 old_commit text:=$old$payment->>'state' is distinct from 'paid' or payment->>'received_by_courier' is distinct from 'true'
 or o.receipt->'courier_collection'->>'courier_id' is distinct from d.courier_id::text$old$;
 ready text:='pitacco_private.food99_prod_payment_ready(o.receipt,o.gross,d.courier_id)';
begin
 select pg_get_functiondef('pitacco_private.food99_prod_own_eligible(uuid,uuid,text,integer)'::regprocedure) into f;
 if strpos(f,ready)=0 then
  if strpos(f,old_eligible)=0 then raise exception '99FOOD_PIN_ELIGIBILITY_UNEXPECTED';end if;
  execute replace(f,old_eligible,ready);
 end if;
 select pg_get_functiondef('pitacco_private.food99_prod_own_commit_code(uuid,uuid,uuid,integer,bigint)'::regprocedure) into f;
 if strpos(f,ready)=0 then
  if strpos(f,old_commit)=0 then raise exception '99FOOD_PIN_COMMIT_UNEXPECTED';end if;
  execute replace(f,old_commit,'not '||ready);
 end if;
end $patch$;
do $test$
declare r jsonb:='{"payment":"PIX","payment_status":"paid","payment_on_delivery":false,"collect_on_delivery":false,"amount_to_collect":0}'; c uuid:=gen_random_uuid();
begin
 assert pitacco_private.food99_prod_payment_ready(r,31.59,c),'prepaid';
 assert not pitacco_private.food99_prod_payment_ready(r||'{"payment_status":"pending"}',31.59,c),'unpaid online';
 assert not pitacco_private.food99_prod_payment_ready(r||'{"amount_to_collect":31.59}',31.59,c),'contradictory prepaid';
 r:='{"payment":"CASH","payment_status":"pending","payment_on_delivery":true,"collect_on_delivery":true,"amount_to_collect":25}';
 assert not pitacco_private.food99_prod_payment_ready(r,25,c),'COD unpaid';
 r:=r||jsonb_build_object('courier_collection',jsonb_build_object('received',true,'courier_id',c));
 assert pitacco_private.food99_prod_payment_ready(r,25,c),'COD paid by correct courier';
 assert not pitacco_private.food99_prod_payment_ready(r,25,gen_random_uuid()),'wrong courier';
end $test$;
commit;
