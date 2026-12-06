-- Positive E2E of own-courier no-code delivery on isolated PostgreSQL only.
-- Requires migration fixtures loaded by web/tests/backend/run.mjs.
-- Never execute on VPS/production; it creates synthetic courier, order and delivery.
begin;
set local statement_timeout='30s';
-- Disposable test only: permit the synthetic order without a commercial contract.
-- This change is inside BEGIN/ROLLBACK and never runs on the production VPS.
update pitacco_private.commercial_billing_control
set require_selected_plan=false where singleton;

do $fixture$
declare
 u uuid:='affff001-0000-4000-8000-000000000001';
 s uuid:='affff001-0000-4000-8000-000000000002';
 c uuid:='affff001-0000-4000-8000-000000000003';
 o uuid:='affff001-0000-4000-8000-000000000004';
 d uuid:='affff001-0000-4000-8000-000000000005';
begin
 insert into auth.users(id,email) values(u,'no-code-ci-courier@example.invalid');
 insert into public.profiles(id,email,role) values(u,'no-code-ci-courier@example.invalid','entregador')
 on conflict(id) do update set role='entregador';
 insert into public.stores(id,name) values(s,'CI No-code Own Delivery');
 insert into public.couriers(id,user_id,name,fleet_type,store_id,active,available)
 values(c,u,'CI Courier','propria',s,true,true);
 insert into public.pitacco_courier_auth_state(user_id,store_id,must_change_password,credentials_issued_at)
 values(u,s,false,now()-interval '1 minute');
 insert into public.orders(id,store_id,channel,gross,source,status,receipt)
 values(o,s,'Delivery próprio',25,'proprio','accepted',
   '{"payment_method":"pix","payment_status":"paid","sales_channel":"venda_direta","merchant_sale_mode":"entrega"}'::jsonb);
 -- Digital menu checkout (only this order may use the no-PIN exception).
 insert into public.public_checkouts(store_id,order_id,request_id,payload,phone,tracking_token)
 values(s,o,'affff001-0000-4000-8000-000000000006',
  '{"fulfillment":"delivery","customer":"CI Cliente"}'::jsonb,'21999999999',
  'affff001-0000-4000-8000-000000000007');
 -- Separate store-created POS order has no digital checkout.
 insert into public.orders(id,store_id,channel,gross,source,status,receipt)
 values('affff001-0000-4000-8000-000000000008',s,'Delivery próprio',25,'proprio','accepted',
   '{"payment_method":"pix","payment_status":"paid"}'::jsonb);
 insert into public.deliveries(id,store_id,order_id,courier_id,
  customer_name,address,status,source,logistics_provider,collected_at,arrived_at)
 values('affff001-0000-4000-8000-000000000009',s,
  'affff001-0000-4000-8000-000000000008',c,'POS teste','CI',
  'retirada','proprio','loja',now()-interval '5 minutes',now()-interval '1 minute');
 insert into public.deliveries(id,store_id,order_id,courier_id,
  customer_name,address,status,source,logistics_provider,collected_at,arrived_at)
 values(d,s,o,c,'Cliente sintético CI','Endereço fictício CI','retirada','proprio','loja',
  now()-interval '5 minutes',now()-interval '1 minute');
 assert exists(select 1 from public.deliveries where id=d and delivery_code_verified_at is null);
end $fixture$;
do $diagnostic$
begin
 assert exists(select 1 from auth.sessions where user_id='affff001-0000-4000-8000-000000000001'::uuid), 'CI auth.sessions synthetic row missing';
 raise notice 'CI courier readiness definition: %', pg_get_functiondef('public.pitacco_courier_session_ready()'::regprocedure);
end $diagnostic$;
create function pg_temp.courier_fixture_diag(p_user uuid)
returns jsonb language sql security definer set search_path='' as $diag$
 select jsonb_build_object(
  'session',exists(select 1 from auth.sessions where user_id=p_user),
  'state',exists(select 1 from public.pitacco_courier_auth_state where user_id=p_user),
  'courier',exists(select 1 from public.couriers where user_id=p_user and active),
  'profile',exists(select 1 from public.profiles where id=p_user and role='entregador')
 )
$diag$;

set local role authenticated;
select set_config('request.jwt.claim.sub','affff001-0000-4000-8000-000000000001',true);
do $test$
declare
 d uuid:='affff001-0000-4000-8000-000000000005';
 o uuid:='affff001-0000-4000-8000-000000000004';
 s uuid:='affff001-0000-4000-8000-000000000002';
 output jsonb;
begin
 if not public.pitacco_courier_session_ready() then
  raise exception 'Courier fixture invalid: uid=%, jwt=%, diagnostic=%', auth.uid(),auth.jwt(),
   pg_temp.courier_fixture_diag('affff001-0000-4000-8000-000000000001');
 end if;
 assert public.pitacco_driver_cardapio_no_code_eligible(d),
   'Digital checkout must be eligible';
 assert not public.pitacco_driver_cardapio_no_code_eligible(
  'affff001-0000-4000-8000-000000000009'),
   'POS order must not be eligible';
 begin
  perform public.pitacco_driver_complete_without_code('affff001-0000-4000-8000-000000000009');
  raise exception 'POS delivery bypassed digital-checkout scope';
 exception when insufficient_privilege then null;
 end;
 output:=public.pitacco_driver_complete_without_code(d);
 assert output->>'delivered'='true' and output->>'confirmation_mode'='without_code',
   'No-code completion must respond as delivered';
 assert exists(select 1 from public.deliveries
  where id=d and status='entregue' and completion_without_code_at is not null
   and delivery_code_verified_at is null), 'Delivery must be completed without forged PIN proof';
 assert public.pitacco_driver_complete_without_code(d)->>'delivered'='true',
   'Retried completion by same courier should be idempotent';
end $test$;
reset role;
do $evidence$
declare
 d uuid:='affff001-0000-4000-8000-000000000005';
 o uuid:='affff001-0000-4000-8000-000000000004';
 s uuid:='affff001-0000-4000-8000-000000000002';
begin
 assert exists(select 1 from pitacco_private.direct_delivery_confirmations
  where delivery_id=d and order_id=o and store_id=s
   and actor='affff001-0000-4000-8000-000000000001'::uuid),
  'Courier evidence row missing';
 assert exists(select 1 from public.operation_audit
  where order_id=o and action='courier_delivery_completed_without_code'
   and details->>'pin_verified'='false'), 'Audit evidence missing';
end $evidence$;
rollback;
