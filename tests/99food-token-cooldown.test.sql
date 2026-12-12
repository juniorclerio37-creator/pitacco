-- Disposable PostgreSQL only. No provider calls, real credentials or orders.
\set ON_ERROR_STOP on
create role anon;
create role authenticated;
create role service_role;
create schema pitacco_private;
create schema pitacco_99food_sandbox;
create table pitacco_99food_sandbox.account(
 store_id uuid primary key,app_id text,shop_id text,app_shop_id text,revision integer,enabled boolean,secret_cipher text
);
create table pitacco_99food_sandbox.enrollment(store_id uuid primary key);
create table pitacco_99food_sandbox.token_gate(app_id text,operation text,reserved_until timestamptz,primary key(app_id,operation));
create table pitacco_99food_sandbox.token_cache(store_id uuid primary key,revision integer,token_cipher text,expiration_raw bigint,updated_at timestamptz);
create table pitacco_private.food99_intake_pilots(store_id uuid primary key,enabled boolean);
create table pitacco_private.food99_action_journal(store_id uuid,state text,action text);
\ir ../docs/sql/99food-sandbox-token-upkeep.sql
-- The fixture intentionally uses the sandbox scope required by the functions.
do $test$
declare s uuid:='1481c0c6-5b87-4737-9d1a-96ae5c1615d9';
 a text:='5764607563784521776'; shop text:='5764620088700830453'; lease timestamptz;
 proof_count int; advanced timestamptz; exp bigint:=extract(epoch from clock_timestamp())::bigint+800;
begin
 insert into pitacco_99food_sandbox.account values(s,a,shop,'10001',3,true,'synthetic');
 insert into pitacco_99food_sandbox.enrollment values(s);
 insert into pitacco_private.food99_intake_pilots values(s,true);
 lease:=(pitacco_private.food99_reserve_token_upkeep(s,a,shop,'10001',3)->>'id')::timestamptz;
 assert lease>clock_timestamp()+interval '220 seconds';
 assert (select count(*)=2 from pitacco_99food_sandbox.token_gate where app_id=a and reserved_until=lease);
 assert pitacco_private.food99_reserve_token_upkeep(s,a,shop,'10001',3) is null;
 assert not pitacco_private.food99_commit_token_upkeep(s,a,shop,'10001',3,lease+interval '1 second',repeat('A',40),exp);
 assert (select count(*)=0 from pitacco_99food_sandbox.token_cache);
 begin
  insert into pitacco_private.food99_action_journal values(s,'reserved','verify_code');
  raise exception 'EXPECTED_TOKEN_GUARD';
 exception when object_not_in_prerequisite_state then
  assert sqlerrm='99FOOD_TOKEN_UNAVAILABLE';
 end;
 assert pitacco_private.food99_commit_token_upkeep(s,a,shop,'10001',3,lease,repeat('A',40),exp);
 assert (select count(*)=2 from pitacco_99food_sandbox.token_gate where app_id=a and reserved_until=lease);
 assert pitacco_private.food99_reserve_token_upkeep(s,a,shop,'10001',3) is null;
 select count(*) into proof_count from pitacco_99food_sandbox.token_gate g
 join pitacco_99food_sandbox.token_cache t on t.store_id=s and t.revision=3
 where g.app_id=a and g.reserved_until>clock_timestamp() and g.operation in ('get','refresh')
 and t.upkeep_confirmed_lease is not null and g.reserved_until=t.upkeep_confirmed_lease
 and t.upkeep_confirmed_at is not null and t.updated_at=t.upkeep_confirmed_at;
 assert proof_count=2;
 insert into pitacco_private.food99_action_journal values(s,'reserved','verify_code');
 update pitacco_99food_sandbox.token_gate set reserved_until=clock_timestamp()-interval '1 second' where app_id=a;
 assert pitacco_private.food99_reserve_token_upkeep(s,a,shop,'10001',3) is null;
 update pitacco_private.food99_action_journal set state='api_acknowledged' where store_id=s;
 update pitacco_99food_sandbox.token_cache set updated_at=updated_at+interval '1 second' where store_id=s;
 assert not exists(select 1 from pitacco_99food_sandbox.token_cache t where t.store_id=s and t.updated_at=t.upkeep_confirmed_at);
 -- An already acknowledged PIN must not deadlock token recovery.
 update pitacco_99food_sandbox.token_gate set reserved_until=clock_timestamp()-interval '1 second' where app_id=a;
 assert (pitacco_private.food99_reserve_token_upkeep(s,a,shop,'10001',3)->>'id')::timestamptz>lease;
 assert not exists(select 1 from pitacco_99food_sandbox.token_gate g join pitacco_99food_sandbox.token_cache t on t.store_id=s where g.app_id=a and g.reserved_until=t.upkeep_confirmed_lease);
 begin
  insert into pitacco_private.food99_action_journal values(s,'reserved','verify_code');
  raise exception 'EXPECTED_TOKEN_GUARD';
 exception when object_not_in_prerequisite_state then
  assert sqlerrm='99FOOD_TOKEN_UNAVAILABLE';
 end;
 select max(reserved_until) into lease from pitacco_99food_sandbox.token_gate where app_id=a;
 assert not pitacco_private.food99_commit_token_upkeep(s,a,shop,'10001',3,lease,repeat('B',40),exp-1);
 assert pitacco_private.food99_commit_token_upkeep(s,a,shop,'10001',3,lease,repeat('B',40),exp);
 assert (select upkeep_expiration_advanced_at is null from pitacco_99food_sandbox.token_cache where store_id=s);
 assert pitacco_private.food99_commit_token_upkeep(s,a,shop,'10001',3,lease,repeat('C',40),exp+300);
 select upkeep_expiration_advanced_at into advanced from pitacco_99food_sandbox.token_cache where store_id=s;
 assert advanced is not null;
 assert pitacco_private.food99_commit_token_upkeep(s,a,shop,'10001',3,lease,repeat('D',40),exp+300);
 assert (select upkeep_expiration_advanced_at=advanced from pitacco_99food_sandbox.token_cache where store_id=s);
 raise notice 'TOKEN_COOLDOWN_EXACT_COMMIT_AND_NEW_LEASE_OK';
end $test$;

-- Minimal isolated request queue: exercise the actual retry migration, without
-- giving browser roles access or changing production data.
alter table pitacco_private.food99_action_journal add column order_id uuid;
create table public.orders(id uuid primary key,store_id uuid,source text,receipt jsonb);
create table pitacco_private.food99_preparation_pilots(store_id uuid primary key,enabled boolean);
create table pitacco_private.food99_preparation_requests(
 id uuid primary key,order_id uuid,store_id uuid,actor_id uuid,action text,state text,
 created_at timestamptz default clock_timestamp(),claimed_at timestamptz,resolved_at timestamptz
);
create function pitacco_private.food99_auto_policy(p_store uuid) returns boolean language sql as $$select true$$;
create function pitacco_private.food99_claim_preparation(p_store uuid) returns jsonb language plpgsql as $claim$
declare req pitacco_private.food99_preparation_requests%rowtype;
begin
 select * into req from pitacco_private.food99_preparation_requests where store_id=p_store and state='queued'
 order by created_at,id limit 1 for update skip locked;
 if not found then return null;end if;
 update pitacco_private.food99_preparation_requests set state='claimed',claimed_at=clock_timestamp() where id=req.id;
 return to_jsonb(req);
end $claim$;
\ir ../docs/sql/99food-sandbox-unsent-retry.sql
do $retrytest$
declare s uuid:='1481c0c6-5b87-4737-9d1a-96ae5c1615d9';
 o uuid:='11111111-1111-4111-8111-111111111111';
 r uuid:='22222222-2222-4222-8222-222222222222';
 a uuid:='33333333-3333-4333-8333-333333333333';
begin
 insert into public.orders values(o,s,'99food','{"provider_sandbox":true,"is_test":true,"test":true,"environment":"sandbox"}');
 insert into pitacco_private.food99_preparation_pilots values(s,true);
 insert into pitacco_private.food99_preparation_requests(id,order_id,store_id,actor_id,action,state,claimed_at) values(r,o,s,a,'ready','claimed',clock_timestamp());
 assert pitacco_private.food99_retry_unsent_preparation(r);
 assert (select state='queued' and claimed_at is null and retry_not_before>clock_timestamp() from pitacco_private.food99_preparation_requests where id=r);
 assert pitacco_private.food99_claim_preparation(s) is null;
 update pitacco_private.food99_preparation_requests set retry_not_before=clock_timestamp()-interval '1 second' where id=r;
 assert pitacco_private.food99_claim_preparation(s)->>'id'=r::text;
 insert into pitacco_private.food99_action_journal(store_id,state,action,order_id) values(s,'unconfirmed','ready',o);
 assert not pitacco_private.food99_retry_unsent_preparation(r);
 assert (select state='claimed' from pitacco_private.food99_preparation_requests where id=r);
 delete from pitacco_private.food99_action_journal where order_id=o;
 update pitacco_private.food99_preparation_requests set actor_id=null,action='confirm',created_at=clock_timestamp()-interval '110 seconds' where id=r;
 assert not pitacco_private.food99_retry_unsent_preparation(r);
 raise notice 'UNSENT_RETRY_JOURNAL_AND_COOLDOWN_OK';
end $retrytest$;

\ir ../docs/sql/99food-sandbox-order-isolation.sql
\ir ../docs/sql/99food-sandbox-order-isolation.sql
do $isolation$
declare s uuid:='1481c0c6-5b87-4737-9d1a-96ae5c1615d9';
 o uuid:='11111111-1111-4111-8111-111111111111';
 other_o uuid:='44444444-4444-4444-8444-444444444444';
 r uuid:='22222222-2222-4222-8222-222222222222';
 blocked uuid:='55555555-5555-4555-8555-555555555555';
 independent uuid:='66666666-6666-4666-8666-666666666666';
 a uuid:='33333333-3333-4333-8333-333333333333';
begin
 update pitacco_private.food99_preparation_requests set state='review' where id=r;
 insert into public.orders values(other_o,s,'99food','{"provider_sandbox":true,"is_test":true,"test":true,"environment":"sandbox"}');
 insert into pitacco_private.food99_preparation_requests(id,order_id,store_id,actor_id,action,state,created_at) values
 (blocked,o,s,a,'ready','queued',clock_timestamp()-interval '20 seconds'),
 (independent,other_o,s,a,'ready','queued',clock_timestamp());
 assert pitacco_private.food99_claim_preparation(s)->>'id'=independent::text;
 assert (select state='queued' from pitacco_private.food99_preparation_requests where id=blocked);
 assert pitacco_private.food99_claim_preparation(s) is null;
 update pitacco_private.food99_preparation_requests set state='confirmed' where id=r;
 insert into pitacco_private.food99_action_journal(store_id,state,action,order_id) values(s,'unconfirmed','confirm',o);
 assert pitacco_private.food99_claim_preparation(s) is null;
 update pitacco_private.food99_action_journal set state='committed' where order_id=o;
 assert pitacco_private.food99_claim_preparation(s)->>'id'=blocked::text;
 raise notice 'ORDER_SCOPED_QUEUE_ISOLATION_OK';
end $isolation$;

-- Test only the binding wrapper with a synthetic reservation function.
create function pitacco_private.food99_reserve_delivery_code(uuid,uuid,uuid,text,uuid,uuid,integer)
returns uuid language sql as $$select '77777777-7777-4777-8777-777777777777'::uuid$$;
\ir ../docs/sql/99food-sandbox-pin-credential.sql
do $binding$
declare s uuid:='1481c0c6-5b87-4737-9d1a-96ae5c1615d9';
 a text:='5764607563784521776'; shop text:='5764620088700830453';
 x uuid:='11111111-1111-4111-8111-111111111111';
 exp bigint; fp text;
begin
 select expiration_raw,md5(token_cipher) into exp,fp from pitacco_99food_sandbox.token_cache where store_id=s;
 assert pitacco_private.food99_reserve_delivery_code_bound(s,x,x,'123',x,x,400,a,shop,'10001',3,repeat('0',32),exp)->>'token_unavailable'='true';
 assert pitacco_private.food99_reserve_delivery_code_bound(s,x,x,'123',x,x,400,a,shop,'10001',3,fp,exp)->>'id'='77777777-7777-4777-8777-777777777777';
 update pitacco_99food_sandbox.token_gate set reserved_until=clock_timestamp()+interval '300 seconds' where app_id=a;
 assert pitacco_private.food99_reserve_delivery_code_bound(s,x,x,'123',x,x,400,a,shop,'10001',3,fp,exp)->>'token_unavailable'='true';
 assert not has_function_privilege('authenticated','pitacco_private.food99_reserve_delivery_code_bound(uuid,uuid,uuid,text,uuid,uuid,integer,text,text,text,integer,text,bigint)','EXECUTE');
 raise notice 'PIN_CREDENTIAL_BINDING_OK';
end $binding$;

-- Exercise the sandbox exception without broadening home-store notifications.
alter table public.orders add column created_at timestamptz default clock_timestamp();
create table public.couriers(id uuid primary key,store_id uuid,active boolean,available boolean,fleet_type text);
create table pitacco_private.food99_courier_pilots(store_id uuid primary key,enabled boolean,cutover_at timestamptz);
create function public.pitacco_courier_test_access(uuid,uuid) returns boolean language sql as $$select true$$;
create table public.deliveries(id uuid,store_id uuid,order_id uuid,courier_id uuid);
create function pitacco_private.enqueue_courier_push() returns trigger language plpgsql security definer set search_path='' as $$
begin
 perform 1 from public.couriers c where c.id=new.courier_id and c.store_id=new.store_id;
 return new;
end $$;
create function public.pitacco_claim_courier_push() returns integer language sql security definer set search_path='' as $$
 select count(*)::integer from public.deliveries d join public.couriers c on c.id=d.courier_id and c.store_id=d.store_id
$$;
\ir ../docs/sql/99food-sandbox-test-courier-push.sql
\ir ../docs/sql/99food-sandbox-test-courier-push.sql
do $push$
declare s uuid:='1481c0c6-5b87-4737-9d1a-96ae5c1615d9';
 c uuid:='d2c2d04a-8545-449f-94f3-b67f5237d6c3';
 o uuid:='11111111-1111-4111-8111-111111111111';
 h uuid:='99999999-9999-4999-8999-999999999999';
begin
 insert into public.couriers values(c,h,true,true,'propria');
 insert into pitacco_private.food99_courier_pilots values(s,true,clock_timestamp()-interval '1 hour');
 update public.orders set receipt=receipt||'{"logistics":"loja"}'::jsonb where id=o;
 assert pitacco_private.food99_test_courier_push_allowed(c,s,o);
 assert not pitacco_private.food99_test_courier_push_allowed(c,h,o);
 assert not pitacco_private.food99_test_courier_push_allowed(h,s,o);
 insert into public.deliveries values(o,s,o,c);
 assert public.pitacco_claim_courier_push()=1;
 update public.orders set receipt=receipt||'{"is_test":false}'::jsonb where id=o;
 assert public.pitacco_claim_courier_push()=0;
 update public.deliveries set store_id=h where id=o;
 assert public.pitacco_claim_courier_push()=1;
 assert not has_function_privilege('authenticated','pitacco_private.food99_test_courier_push_allowed(uuid,uuid,uuid)','EXECUTE');
 raise notice 'SANDBOX_COURIER_PUSH_SCOPE_OK';
end $push$;

\ir ../docs/sql/99food-sandbox-overlap-close.sql
do $overlap$
declare s uuid:='1481c0c6-5b87-4737-9d1a-96ae5c1615d9';
 a text:='5764607563784521776'; l timestamptz:=clock_timestamp()+interval '240 seconds';
 exp bigint; advanced timestamptz;
begin
 select expiration_raw,upkeep_expiration_advanced_at into exp,advanced from pitacco_99food_sandbox.token_cache where store_id=s;
 update pitacco_99food_sandbox.token_gate set reserved_until=l where app_id=a;
 assert pitacco_private.food99_commit_token_upkeep(s,a,'5764620088700830453','10001',3,l,repeat('E',40),exp);
 assert (select upkeep_confirmed_lease=l and upkeep_expiration_advanced_at is not distinct from advanced from pitacco_99food_sandbox.token_cache where store_id=s);
 assert pitacco_private.food99_close_old_overlap(s,3,l+interval '1 second',exp);
 assert (select upkeep_confirmed_lease=l from pitacco_99food_sandbox.token_cache where store_id=s);
 assert pitacco_private.food99_close_old_overlap(s,3,l,exp);
 assert (select upkeep_confirmed_lease is null from pitacco_99food_sandbox.token_cache where store_id=s);
 assert (select count(*)=2 from pitacco_99food_sandbox.token_gate where app_id=a and reserved_until=l);
 assert pitacco_private.food99_commit_token_upkeep(s,a,'5764620088700830453','10001',3,l,repeat('F',40),exp+300);
 assert pitacco_private.food99_close_old_overlap(s,3,l,exp);
 assert (select upkeep_confirmed_lease=l and expiration_raw=exp+300 from pitacco_99food_sandbox.token_cache where store_id=s);
 assert not has_function_privilege('authenticated','pitacco_private.food99_close_old_overlap(uuid,integer,timestamptz,bigint)','EXECUTE');
 raise notice 'OLD_CACHE_PROOF_REVOKED_WITHOUT_TOUCHING_NEW_TOKEN_OK';
end $overlap$;
