-- Run only in a disposable, empty database. All identities and payments are fixtures.
create role anon;
create role authenticated;
create role service_role;
create schema auth;
create schema pitacco_private;

create function auth.uid() returns uuid language sql stable as
 $$ select nullif(current_setting('fixture.actor',true),'')::uuid $$;
create function auth.jwt() returns jsonb language sql stable as
 $$ select jsonb_build_object('session_id',current_setting('fixture.session',true)) $$;
create table public.stores(id uuid primary key);
create table public.orders(id uuid primary key,store_id uuid,request_id uuid,source text,status text,
 preparation_status text,receipt jsonb,gross numeric);
create table public.public_checkouts(request_id uuid,order_id uuid,store_id uuid,
 tracking_token uuid,expires_at timestamptz);
create table public.deliveries(order_id uuid,store_id uuid,status text,logistics_provider text);
create table public.profiles(id uuid,role text);
create table public.operation_audit(store_id uuid,order_id uuid,actor uuid,action text,details jsonb);
create function public.dg_clean_text(text) returns text language sql as $$select $1$$;
create table public.fixture_managers(store_id uuid,actor uuid,session_id text);
create function public.is_store_manager(uuid) returns boolean language sql stable as
 $$ select exists(select 1 from public.fixture_managers where store_id=$1 and actor=auth.uid()) $$;
create function pitacco_private.integration_lalamove_manager_allowed(uuid,uuid,text)
returns boolean language sql stable as
 $$ select exists(select 1 from public.fixture_managers where store_id=$1 and actor=$2 and session_id=$3) $$;
create table pitacco_private.mp_production_oauth_connection
 (store_id uuid,merchant_user_id text,expires_at timestamptz,credential_revision bigint,platform_revision bigint);
create table pitacco_private.integration_credential_vault
 (provider text,environment text,store_id uuid,revision bigint,revoked_at timestamptz,key_id text,iv text,ciphertext text);

\ir ../docs/sql/mercado-pago-commercial-pix-intents.sql
alter table pitacco_private.mp_commercial_pix_intent add column order_id uuid,
 add column finalization_state text;
\ir ../docs/sql/mercado-pago-commercial-refunds.sql

begin;
do $test$
declare
 store_a uuid:='00000000-0000-4000-8000-000000000001';
 store_b uuid:='00000000-0000-4000-8000-000000000002';
 manager_a uuid:='00000000-0000-4000-8000-000000000003';
 manager_b uuid:='00000000-0000-4000-8000-000000000004';
 order_a uuid:='00000000-0000-4000-8000-000000000005';
 order_b uuid:='00000000-0000-4000-8000-000000000006';
 order_old uuid:='00000000-0000-4000-8000-000000000007';
 checkout_a uuid:=gen_random_uuid();
 checkout_b uuid:=gen_random_uuid();
 checkout_old uuid:=gen_random_uuid();
 token_a uuid:=gen_random_uuid();
 token_old uuid:=gen_random_uuid();
 claim jsonb;
 second_claim jsonb;
 rid uuid;
 lease_id uuid;
begin
 insert into public.stores values (store_a),(store_b);
 insert into public.fixture_managers values (store_a,manager_a,'session-a'),(store_b,manager_b,'session-b');
 insert into public.orders values
  (order_a,store_a,checkout_a,'proprio','accepted','ready','{"mp_payment_id":"123","payment_status":"paid"}',8),
  (order_b,store_b,checkout_b,'proprio','accepted','ready','{"mp_payment_id":"456","payment_status":"paid"}',8),
  (order_old,store_a,checkout_old,'proprio','accepted','ready','{"mp_payment_id":"789","payment_status":"paid"}',8);
 insert into public.public_checkouts values
  (checkout_a,order_a,store_a,token_a,now()+interval '1 hour'),
  (checkout_b,order_b,store_b,gen_random_uuid(),now()+interval '1 hour'),
  (checkout_old,order_old,store_a,token_old,now()-interval '1 hour');
 insert into pitacco_private.mp_commercial_pix_intent
  (store_id,checkout_id,order_id,merchant_user_id,platform_revision,credential_revision,amount_cents,
   checkout_fingerprint,expires_at,dispatch_state,payment_id,payment_status,provider_updated_at,approved_at,finalization_state)
 select store_id,request_id,id,case when store_id=store_a then '11' else '22' end,1,1,800,repeat('a',64),
  now()+interval '1 hour','recorded',receipt->>'mp_payment_id','approved',now()-interval '1 minute',now(),'completed'
 from public.orders;
 insert into pitacco_private.mp_production_oauth_connection values(store_a,'11',now()+interval '1 hour',1,1);
 insert into pitacco_private.integration_credential_vault values
  ('mercado-pago','production',store_a,1,null,'fixture','iv','ciphertext'),
  ('mercado-pago','production',null,1,null,'fixture','iv','ciphertext');

 perform set_config('fixture.actor',manager_a::text,true);
 perform set_config('fixture.session','session-a',true);
 perform public.pitacco_cancel_active_order(order_old,'Contenção ativa');
 assert not exists(select 1 from pitacco_private.mp_commercial_refund), 'default scope must be empty';
 insert into pitacco_private.mp_commercial_refund_scope values(store_a,'11',now()+interval '1 hour');
 perform public.pitacco_cancel_active_order(order_old,'Sem reprocessar histórico');
 assert not exists(select 1 from pitacco_private.mp_commercial_refund), 'historical cancellation replay must not queue';
 begin
  perform public.pitacco_cancel_active_order(order_b,'Outra loja');
  raise exception 'cross-store cancellation accepted';
 exception when insufficient_privilege then null;
 end;
 begin
  perform public.pitacco_mp_cancelled_payment_review(store_b);
  raise exception 'cross-store review accepted';
 exception when insufficient_privilege then null;
 end;
 perform set_config('fixture.actor',manager_b::text,true);
 perform set_config('fixture.session','session-b',true);
 perform public.pitacco_cancel_active_order(order_b,'Loja sem homologação');
 assert not exists(select 1 from pitacco_private.mp_commercial_refund), 'another merchant must stay out of scope';

 perform set_config('fixture.actor',manager_a::text,true);
 perform set_config('fixture.session','session-a',true);
 perform public.pitacco_cancel_active_order(order_a,'Cancelamento de teste');
 perform public.pitacco_cancel_active_order(order_a,'Repetição');
 assert (select count(*)=1 from pitacco_private.mp_commercial_refund), 'one intent per paid order';
 assert (select status='cancelled' from public.orders where id=order_a), 'order cancellation is independent';
 assert public.pitacco_track_cancelled_pix(token_a)='processing', 'valid token exposes only coarse pending state';
 assert public.pitacco_track_cancelled_pix(token_old) is null, 'expired token must be rejected';
 assert public.pitacco_track_cancelled_pix(gen_random_uuid()) is null, 'unknown token must be rejected';
 assert not has_function_privilege('authenticated','public.pitacco_mp_commercial_refund_claim()','execute');
 assert not has_function_privilege('anon','public.pitacco_mp_commercial_refund_begin(uuid,uuid,bigint)','execute');
 assert not has_function_privilege('authenticated','public.pitacco_mp_commercial_refund_finish(uuid,uuid,text,text,timestamptz)','execute');
 assert not has_table_privilege('service_role','pitacco_private.mp_commercial_refund','update');

 claim:=public.pitacco_mp_commercial_refund_claim();
 assert claim->>'state'='queued' and claim#>>'{attempt,payment_id}'='123', 'claim must belong to order A';
 rid:=(claim->>'id')::uuid;
 lease_id:=(claim->>'lease')::uuid;
 assert public.pitacco_mp_commercial_refund_claim() is null, 'active lease excludes a second claim';
 assert not public.pitacco_mp_commercial_refund_begin(rid,gen_random_uuid(),1), 'wrong lease cannot submit';
 assert not public.pitacco_mp_commercial_refund_begin(rid,lease_id,2), 'different credential cannot submit';
 perform set_config('fixture.session','revoked',true);
 delete from public.fixture_managers where actor=manager_a;
 assert not public.pitacco_mp_commercial_refund_begin(rid,lease_id,1), 'manager authorization must be rechecked';
 insert into public.fixture_managers values (store_a,manager_a,'session-a');
 perform set_config('fixture.session','session-a',true);
 assert public.pitacco_mp_commercial_refund_begin(rid,lease_id,1), 'first submission has a permit';
 assert not public.pitacco_mp_commercial_refund_begin(rid,lease_id,1), 'submission permit is single-use';

 update pitacco_private.mp_commercial_refund set next_check_at=now() where id=rid;
 second_claim:=public.pitacco_mp_commercial_refund_claim();
 assert second_claim->>'state'='processing' and second_claim->>'may_submit'='false';
 assert not public.pitacco_mp_commercial_refund_finish(rid,lease_id,'refunded','confirmed',now()),
  'stale worker cannot confirm a refund';
 lease_id:=(second_claim->>'lease')::uuid;
 assert public.pitacco_mp_commercial_refund_finish(rid,lease_id,'refunded','confirmed',now());
 assert public.pitacco_track_cancelled_pix(token_a)='refunded';
 assert (select payment_status='refunded' from pitacco_private.mp_commercial_pix_intent where order_id=order_a);
 assert (select count(*)=3 from public.operation_audit where order_id=order_a and action like 'mp_pix_refund_%');
 assert public.pitacco_mp_commercial_refund_claim() is null;
end $test$;
rollback;

-- Isolated compatibility stubs for the existing checkout authorization API.
create table pitacco_private.mp_commercial_pix_store(store_id uuid primary key,enabled boolean not null);
alter table pitacco_private.mp_commercial_pix_intent add column abandoned_at timestamptz;
create function pitacco_private.mp_commercial_pix_eligible(uuid) returns boolean language sql stable as
 $$ select exists(select 1 from pitacco_private.mp_production_oauth_connection where store_id=$1 and expires_at>now()) $$;
create function public.pitacco_mp_commercial_store_set(p_store uuid,p_enabled boolean) returns jsonb
 language plpgsql security definer set search_path='' as $f$
begin
 perform public.pitacco_mp_commercial_store_status(p_store);
 insert into pitacco_private.mp_commercial_pix_store values(p_store,p_enabled)
 on conflict(store_id) do update set enabled=excluded.enabled;
 return public.pitacco_mp_commercial_store_status(p_store);
end $f$;
\ir ../docs/sql/mercado-pago-commercial-refund-release.sql

begin;
do $test$
declare
 s uuid:=gen_random_uuid(); b uuid:=gen_random_uuid(); actor_id uuid:=gen_random_uuid();
 old_order uuid:=gen_random_uuid(); new_order uuid:=gen_random_uuid();
 old_checkout uuid:=gen_random_uuid(); new_checkout uuid:=gen_random_uuid();
 old_intent uuid; new_intent uuid;
 pre_consent_reservation uuid; post_consent_reservation uuid;
 consent_time timestamptz;
begin
 insert into public.stores values(s),(b);
 insert into public.fixture_managers values(s,actor_id,'session-a');
 perform set_config('fixture.actor',actor_id::text,true);
 perform set_config('fixture.session','session-a',true);
 insert into pitacco_private.mp_production_oauth_connection values
 (s,'11',now()+interval '1 hour',1,1),(b,'22',now()+interval '1 hour',1,1);
 insert into pitacco_private.integration_credential_vault values
 ('mercado-pago','production',s,1,null,'fixture','iv','ciphertext'),
 ('mercado-pago','production',null,1,null,'fixture','iv','ciphertext');
 insert into pitacco_private.mp_commercial_pix_store values(s,true);
 assert not pitacco_private.mp_commercial_pix_ready(s),'release off blocks charging even with old merchant preference';
 begin
  perform public.pitacco_mp_commercial_store_enable_with_refunds(s);
  raise exception 'release off accepted';
 exception when insufficient_privilege then null; end;
 update pitacco_private.mp_commercial_refund_release set enabled=true;
 assert not pitacco_private.mp_commercial_pix_ready(s),'legacy enabled is not consent';
 insert into pitacco_private.mp_commercial_pix_intent
 (store_id,checkout_id,merchant_user_id,platform_revision,credential_revision,amount_cents,checkout_fingerprint,created_at,expires_at)
 values(s,gen_random_uuid(),'11',1,1,800,repeat('b',64),now()-interval '1 minute',now()+interval '35 minutes') returning id into pre_consent_reservation;
 assert not pitacco_private.mp_commercial_pix_claim(pre_consent_reservation),'legacy preference cannot dispatch';
 begin
  perform public.pitacco_mp_commercial_store_enable_with_refunds(b);
  raise exception 'cross-store consent accepted';
 exception when insufficient_privilege then null; end;
 assert (public.pitacco_mp_commercial_store_enable_with_refunds(s)->>'refund_authorized')::boolean;
 assert pitacco_private.mp_commercial_pix_ready(s);
 select authorized_at into consent_time from pitacco_private.mp_commercial_refund_consent where store_id=s;
 perform public.pitacco_mp_commercial_store_enable_with_refunds(s);
 assert (select authorized_at=consent_time from pitacco_private.mp_commercial_refund_consent where store_id=s),'same-account activation must preserve consent date';
 assert not pitacco_private.mp_commercial_pix_claim(pre_consent_reservation),'reservation before consent may never dispatch';
 insert into pitacco_private.mp_commercial_pix_intent
 (store_id,checkout_id,merchant_user_id,platform_revision,credential_revision,amount_cents,checkout_fingerprint,created_at,expires_at)
 values(s,gen_random_uuid(),'11',1,1,800,repeat('c',64),now(),now()+interval '35 minutes') returning id into post_consent_reservation;
 assert pitacco_private.mp_commercial_pix_claim(post_consent_reservation),'new reservation with consent may dispatch';
 assert not pitacco_private.mp_commercial_pix_claim(post_consent_reservation),'payment dispatch remains single-use';
 insert into public.orders values
  (old_order,s,old_checkout,'proprio','accepted','ready','{"mp_payment_id":"123","payment_status":"paid"}',8),
  (new_order,s,new_checkout,'proprio','accepted','ready','{"mp_payment_id":"456","payment_status":"paid"}',8);
 insert into public.public_checkouts values
  (old_checkout,old_order,s,gen_random_uuid(),now()+interval '1 hour'),
  (new_checkout,new_order,s,gen_random_uuid(),now()+interval '1 hour');
 insert into pitacco_private.mp_commercial_pix_intent
  (store_id,checkout_id,order_id,merchant_user_id,platform_revision,credential_revision,amount_cents,
   checkout_fingerprint,created_at,expires_at,dispatch_state,payment_id,payment_status,provider_updated_at,approved_at,finalization_state)
 values
  (s,old_checkout,old_order,'11',1,1,800,repeat('a',64),now()-interval '1 day',now()+interval '1 hour','recorded','123','approved',now(),now(),'completed')
 returning id into old_intent;
 insert into pitacco_private.mp_commercial_pix_intent
  (store_id,checkout_id,order_id,merchant_user_id,platform_revision,credential_revision,amount_cents,
   checkout_fingerprint,created_at,expires_at,dispatch_state,payment_id,payment_status,provider_updated_at,approved_at,finalization_state)
 values
  (s,new_checkout,new_order,'11',1,1,800,repeat('a',64),now(),now()+interval '1 hour','recorded','456','approved',now(),now(),'completed')
 returning id into new_intent;
 assert not pitacco_private.mp_commercial_refund_scope_allowed(old_intent,s,'11');
 assert not pitacco_private.mp_commercial_refund_scope_allowed(new_intent,b,'22');
 assert pitacco_private.mp_commercial_refund_scope_allowed(new_intent,s,'11');
 perform public.pitacco_mp_commercial_store_set(s,false);
 assert not pitacco_private.mp_commercial_pix_ready(s);
 assert pitacco_private.mp_commercial_refund_scope_allowed(new_intent,s,'11'),'turning off charges preserves refund eligibility';
 perform public.pitacco_cancel_active_order(old_order,'Pedido anterior');
 assert not exists(select 1 from pitacco_private.mp_commercial_refund);
 perform public.pitacco_cancel_active_order(new_order,'Pedido autorizado');
 assert (select count(*)=1 from pitacco_private.mp_commercial_refund);
 update pitacco_private.mp_production_oauth_connection set merchant_user_id='33' where store_id=s;
 assert not pitacco_private.mp_commercial_refund_scope_allowed(new_intent,s,'11'),'new receiving account cannot inherit consent';
 assert not pitacco_private.mp_commercial_pix_ready(s);
 update pitacco_private.mp_production_oauth_connection set merchant_user_id='11' where store_id=s;
 update pitacco_private.mp_commercial_refund_release set enabled=false;
 assert not pitacco_private.mp_commercial_refund_scope_allowed(new_intent,s,'11');
 assert not has_table_privilege('authenticated','pitacco_private.mp_commercial_refund_consent','insert');
 assert not has_function_privilege('anon','public.pitacco_mp_commercial_store_enable_with_refunds(uuid)','execute');
end $test$;
rollback;
