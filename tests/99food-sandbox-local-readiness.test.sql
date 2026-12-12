\set ON_ERROR_STOP on
-- Disposable CI PostgreSQL fixture, never run against a deployed database.
create role anon;
create role authenticated;
create role service_role;
create schema auth;
create schema pitacco_private;
create table auth.users(id uuid primary key,banned_until timestamptz);
create table public.stores(id uuid primary key);
create table public.store_members(store_id uuid,user_id uuid,role text);
create table public.orders(id uuid primary key,store_id uuid,source text,status text,preparation_status text,request_id uuid,receipt jsonb,created_at timestamptz);
create table public.deliveries(id uuid primary key default gen_random_uuid(),store_id uuid,order_id uuid,courier_id uuid,source text,logistics_provider text,status text,collected_at timestamptz,customer_name text,address text,requires_delivery_code boolean);
create table public.operation_audit(store_id uuid,order_id uuid,actor uuid,action text,details jsonb);
create table pitacco_private.food99_preparation_requests(id uuid primary key,order_id uuid,store_id uuid,actor_id uuid,action text,state text,resolved_at timestamptz);
create table pitacco_private.food99_preparation_pilots(store_id uuid,enabled boolean);
create table pitacco_private.food99_dispatch_pilots(store_id uuid,enabled boolean,cutover_at timestamptz);
create table pitacco_private.food99_departure_pilots(store_id uuid,enabled boolean,cutover_at timestamptz);
create table pitacco_private.food99_action_journal(id uuid primary key default gen_random_uuid(),order_id uuid,store_id uuid,request_id uuid,provider_order_id text,action text,state text,provider_status integer,actor_id uuid,expected_status integer,provider_errno integer,acknowledged_at timestamptz,committed_at timestamptz);
create function pitacco_private.control_store_order_gate(uuid) returns jsonb language sql stable as $$select case when current_setting('fixture.blocked',true)='yes' then '{"orders_blocked":true,"plan_access":"ready"}'::jsonb else '{"orders_blocked":false,"plan_access":"ready"}'::jsonb end$$;
\ir ../docs/sql/99food-sandbox-local-readiness.sql
begin;
do $test$
declare s uuid:=gen_random_uuid(); a uuid:=gen_random_uuid(); o uuid:=gen_random_uuid(); q uuid:=gen_random_uuid(); ext text:='9000000000000000001'; j uuid:=gen_random_uuid();
begin
 insert into public.stores values(s);
 insert into auth.users values(a,null);
 insert into public.store_members values(s,a,'gestor');
 insert into public.orders values(o,s,'99food','accepted','preparing',j,
 jsonb_build_object('provider_status',200,'provider_sandbox',true,'is_test',true,'test',true,'environment','sandbox','logistics','loja','external_order_id',ext,'address','Rua de teste','customer','Cliente CI'),clock_timestamp());
 insert into pitacco_private.food99_preparation_requests values(q,o,s,a,'ready','claimed',null);
 insert into pitacco_private.food99_preparation_pilots values(s,true);
 insert into pitacco_private.food99_dispatch_pilots values(s,true,now()-interval '1 minute');
 insert into pitacco_private.food99_departure_pilots values(s,false,now()-interval '1 minute');
 insert into pitacco_private.food99_action_journal(order_id,store_id,request_id,provider_order_id,action,state,provider_status) values(o,s,j,ext,'confirm','committed',200);
 assert not pitacco_private.food99_commit_local_ready(q,ext,200,clock_timestamp()),'no ready ACK';
 insert into pitacco_private.food99_action_journal(order_id,store_id,request_id,provider_order_id,action,state,actor_id,expected_status,provider_errno,acknowledged_at) values(o,s,j,ext,'ready','api_acknowledged',a,200,0,clock_timestamp());
 assert not pitacco_private.food99_commit_local_ready(q,ext,200,clock_timestamp()),'pilot disabled';
 update pitacco_private.food99_departure_pilots set enabled=true;
 assert not pitacco_private.food99_commit_local_ready(q,ext,400,clock_timestamp()),'already dispatched';
 assert not pitacco_private.food99_commit_local_ready(q,'9000000000000000002',200,clock_timestamp()),'wrong order';
 assert not pitacco_private.food99_commit_local_ready(q,ext,200,clock_timestamp()-interval '31 seconds'),'stale detail';
 update auth.users set banned_until=now()+interval '1 hour' where id=a;
 assert not pitacco_private.food99_commit_local_ready(q,ext,200,clock_timestamp()),'banned manager';
 update auth.users set banned_until=null where id=a;
 perform set_config('fixture.blocked','yes',true);
 assert not pitacco_private.food99_commit_local_ready(q,ext,200,clock_timestamp()),'blocked store';
 perform set_config('fixture.blocked','no',true);
 insert into pitacco_private.food99_preparation_requests values(gen_random_uuid(),o,s,a,'cancel','queued',null);
 assert not pitacco_private.food99_commit_local_ready(q,ext,200,clock_timestamp()),'pending cancellation';
 delete from pitacco_private.food99_preparation_requests where action='cancel';
 assert not exists(select 1 from public.deliveries),'no delivery before local ready';
 assert pitacco_private.food99_commit_local_ready(q,ext,200,clock_timestamp()),'local ready';
 assert (select preparation_status='ready' and receipt->'provider_status'='200'::jsonb and receipt->'provider_ready_at_status_200'='true'::jsonb and receipt?'provider_ready_confirmed_at' from public.orders where id=o),'external status not advanced';
 assert (select count(*)=1 from public.deliveries where order_id=o and status='pendente' and courier_id is null and collected_at is null and requires_delivery_code),'single unassigned delivery';
 assert (select state='confirmed' from pitacco_private.food99_preparation_requests where id=q);
 assert (select state='committed' and provider_status=200 from pitacco_private.food99_action_journal where action='ready');
 assert not pitacco_private.food99_commit_local_ready(q,ext,200,clock_timestamp()),'no duplicate';
 assert not has_function_privilege('authenticated','pitacco_private.food99_commit_local_ready(uuid,text,integer,timestamptz)','EXECUTE');
 assert not has_table_privilege('authenticated','pitacco_private.food99_local_ready_proofs','INSERT');
end $test$;
rollback;
