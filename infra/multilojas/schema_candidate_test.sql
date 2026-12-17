-- Run via psql -v ON_ERROR_STOP=1 on a disposable database with current base schema.
-- No automatic production installation.
begin;
\ir schema_candidate.sql

insert into public.stores(id,name) values
 ('d4090000-0000-4000-8000-000000000001','Multilojas fixture A'),
 ('d4090000-0000-4000-8000-000000000002','Multilojas fixture B');

do $$
declare
 a uuid:='d4090000-0000-4000-8000-000000000001';
 b uuid:='d4090000-0000-4000-8000-000000000002';
 c uuid; rev uuid; i integer; channel text; external_id text;
begin
 foreach channel in array array['ifood','99food'] loop
  for i in 1..3 loop
   external_id:=case channel when 'ifood' then 'd4090000-0000-4000-8000-00000000000'||i::text else (9000000000000000000+i)::text end;
   insert into pitacco_private.marketplace_connections_v2(store_id,provider,environment,external_shop_id,slot)
    values(a,channel,'production',external_id,i);
  end loop;
 end loop;
 assert (select count(*) from pitacco_private.marketplace_connections_v2 where store_id=a)=6;
 begin
  insert into pitacco_private.marketplace_connections_v2(store_id,provider,environment,external_shop_id,slot)
   values(a,'99food','production','9000000000000000004',4);
  raise exception 'Fourth slot unexpectedly accepted';
 exception when check_violation then null; end;
 begin
  insert into pitacco_private.marketplace_connections_v2(store_id,provider,environment,external_shop_id,slot)
   values(a,'99food','production','9000000000000000004',1);
  raise exception 'Duplicate slot unexpectedly accepted';
 exception when unique_violation then null; end;
 begin
  insert into pitacco_private.marketplace_connections_v2(store_id,provider,environment,external_shop_id,slot)
   values(b,'99food','production','9000000000000000001',1);
  raise exception 'Provider identity reused across tenants';
 exception when unique_violation then null; end;
 insert into pitacco_private.marketplace_connections_v2(store_id,provider,environment,external_shop_id,slot)
  values(a,'99food','sandbox','9000000000000000001',1);
 select id into c from pitacco_private.marketplace_connections_v2 where store_id=a and provider='99food' and environment='production' and slot=1;
 insert into pitacco_private.marketplace_brand_revisions_v2(connection_id,store_id,provider,environment,name,logo_sha256)
  values(c,a,'99food','production','Marca original',repeat('a',64)) returning revision into rev;
 begin
  insert into pitacco_private.marketplace_brand_revisions_v2(connection_id,store_id,provider,environment,name)
   values(c,b,'99food','production','Marca incorreta');
  raise exception 'Cross-tenant brand unexpectedly accepted';
 exception when foreign_key_violation then null; end;
 insert into pitacco_private.marketplace_brand_revisions_v2(connection_id,store_id,provider,environment,name,logo_sha256)
  values(c,a,'99food','production','Marca atualizada',repeat('b',64));
 assert (select name from pitacco_private.marketplace_brand_revisions_v2 where revision=rev)='Marca original';
 begin
  update pitacco_private.marketplace_brand_revisions_v2 set name='Alteração histórica' where revision=rev;
  raise exception 'Historical brand unexpectedly editable';
 exception when raise_exception then
  if sqlerrm<>'Historical marketplace brand revision is immutable' then raise; end if;
 end;
end $$;

do $$
declare role_name text; rel text;
begin
 foreach role_name in array array['anon','authenticated','service_role'] loop
  foreach rel in array array['marketplace_connections_v2','marketplace_brand_revisions_v2','marketplace_order_identity_v2','marketplace_logo_assets_v2','marketplace_brand_current_v2'] loop
   assert not has_table_privilege(role_name,'pitacco_private.'||rel,'SELECT,INSERT,UPDATE,DELETE');
  end loop;
 end loop;
end $$;
do $brand_revision_test$
declare
 a uuid:='d4090000-0000-4000-8000-000000000001';
 b uuid:='d4090000-0000-4000-8000-000000000002';
 c uuid; other_c uuid; first_rev uuid; second_rev uuid; third_rev uuid;
begin
 select id into c from pitacco_private.marketplace_connections_v2
 where store_id=a and provider='99food' and environment='production' and slot=1;
 select id into other_c from pitacco_private.marketplace_connections_v2
 where store_id=a and provider='99food' and environment='production' and slot=2;
 begin
  perform pitacco_private.marketplace_brand_save_v2(a,c,null,'Marca','keep',null);
  raise exception 'Pending connection unexpectedly writable';
 exception when raise_exception then
  if sqlerrm<>'Marketplace connection unavailable' then raise; end if;
 end;
 update pitacco_private.marketplace_connections_v2 set state='authorized' where id in(c,other_c);
 insert into pitacco_private.marketplace_logo_assets_v2(connection_id,store_id,provider,environment,sha256,mime,size_bytes)
 values(c,a,'99food','production',repeat('c',64),'image/png',128),
 (other_c,a,'99food','production',repeat('d',64),'image/png',128);
 first_rev:=pitacco_private.marketplace_brand_save_v2(a,c,null,'Marca inicial','replace',repeat('c',64));
 second_rev:=pitacco_private.marketplace_brand_save_v2(a,c,first_rev,'Marca atualizada','keep',null);
 assert (select logo_sha256 from pitacco_private.marketplace_brand_revisions_v2 where revision=second_rev)=repeat('c',64);
 begin
  perform pitacco_private.marketplace_brand_save_v2(a,c,first_rev,'Desatualizado','remove',null);
  raise exception 'Stale revision unexpectedly writable';
 exception when raise_exception then
  if sqlerrm<>'Brand revision conflict' then raise; end if;
 end;
 begin
  perform pitacco_private.marketplace_brand_save_v2(a,c,second_rev,'Marca errada','replace',repeat('d',64));
  raise exception 'Other connection logo unexpectedly accepted';
 exception when raise_exception then
  if sqlerrm<>'Verified logo unavailable' then raise; end if;
 end;
 begin
  perform pitacco_private.marketplace_brand_save_v2(b,c,second_rev,'Outra loja','keep',null);
  raise exception 'Cross tenant write unexpectedly accepted';
 exception when raise_exception then
  if sqlerrm<>'Marketplace connection unavailable' then raise; end if;
 end;
 third_rev:=pitacco_private.marketplace_brand_save_v2(a,c,second_rev,'Sem logotipo','remove',null);
 assert (select logo_sha256 from pitacco_private.marketplace_brand_revisions_v2 where revision=third_rev) is null;
 assert (select logo_sha256 from pitacco_private.marketplace_brand_revisions_v2 where revision=first_rev)=repeat('c',64);
 assert (select revision from pitacco_private.marketplace_brand_current_v2 where connection_id=c)=third_rev;
 assert not has_function_privilege('authenticated','pitacco_private.marketplace_brand_save_v2(uuid,uuid,uuid,text,text,text)','EXECUTE');
 assert not has_function_privilege('service_role','pitacco_private.marketplace_brand_save_v2(uuid,uuid,uuid,text,text,text)','EXECUTE');
end $brand_revision_test$;


do $private_bucket_test$
begin
 assert exists(select 1 from storage.buckets where id='pitacco-marketplace-logos'
  and public=false and file_size_limit=5242880 and allowed_mime_types=array['image/png','image/jpeg']::text[]);
 assert exists(select 1 from pg_catalog.pg_policies where schemaname='storage'
  and tablename='objects' and policyname='marketplace_logos_no_direct_client_access_v2'
  and permissive='RESTRICTIVE' and cmd='ALL'
  and roles @> array['anon','authenticated']::name[]);
end $private_bucket_test$;
-- Prove restrictive policy wins even against a broad permissive policy.
-- These grants, objects and policy exist ONLY in this transaction.
grant select,insert on storage.objects to authenticated,anon;
create policy multilojas_fixture_allow_all on storage.objects
 as permissive for all to anon,authenticated using(true) with check(true);
insert into storage.objects(id,bucket_id,name)
 values(gen_random_uuid(),'pitacco-marketplace-logos','fixture/private');
set local role authenticated;
do $client_bucket_test$
begin
 assert not exists(select 1 from storage.objects where bucket_id='pitacco-marketplace-logos');
 begin
  insert into storage.objects(id,bucket_id,name)
   values(gen_random_uuid(),'pitacco-marketplace-logos','fixture/forbidden');
  raise exception 'Direct client upload unexpectedly allowed';
 exception when insufficient_privilege then null;
 end;
end $client_bucket_test$;
reset role;

do $order_identity_test$
declare
 a uuid:='d4090000-0000-4000-8000-000000000001';
 b uuid:='d4090000-0000-4000-8000-000000000002';
 shop_a text:='d4090000-0000-4000-8000-000000000001';
 shop_b text:='d4090000-0000-4000-8000-000000000002';
 ext_a text:='d4090000-0000-4000-8000-000000000011';
 ext_b text:='d4090000-0000-4000-8000-000000000012';
 c uuid; c2 uuid; o uuid; o2 uuid; rev uuid; result jsonb; previous jsonb;
begin
 select id into c from pitacco_private.marketplace_connections_v2 where store_id=a
  and provider='ifood' and environment='production' and slot=1;
 select id into c2 from pitacco_private.marketplace_connections_v2 where store_id=a
  and provider='ifood' and environment='production' and slot=2;
 update pitacco_private.marketplace_connections_v2 set state='authorized' where id in(c,c2);
 rev:=pitacco_private.marketplace_brand_save_v2(a,c,null,'Marca A','keep',null);
 perform pitacco_private.marketplace_brand_save_v2(a,c2,null,'Marca B','keep',null);
 insert into public.orders(store_id,channel,source,status,preparation_status,gross,request_id,receipt)
 values(a,'iFood','ifood','pending','preparing',20,gen_random_uuid(),
  jsonb_build_object('external_order_id',ext_a,'merchant_id',shop_a,'display_number','1234','total',20))
 returning id into o;
 previous:=pitacco_private.marketplace_bind_order_v2(o,a,'ifood','production',shop_a,ext_a);
 assert previous->'marketplace_identity'->>'name'='Marca A';
 assert previous->>'marketplace_connection_id'=c::text;
 perform pitacco_private.marketplace_brand_save_v2(a,c,rev,'Marca A nova','keep',null);
 result:=pitacco_private.marketplace_bind_order_v2(o,a,'ifood','production',shop_a,ext_a);
 assert result=previous;
 insert into public.orders(store_id,channel,source,status,preparation_status,gross,request_id,receipt)
 values(a,'iFood','ifood','pending','preparing',20,gen_random_uuid(),
  jsonb_build_object('external_order_id',ext_b,'merchant_id',shop_b,'display_number','1234','total',20))
 returning id into o2;
 result:=pitacco_private.marketplace_bind_order_v2(o2,a,'ifood','production',shop_b,ext_b);
 assert result->'marketplace_identity'->>'name'='Marca B';
 assert result->>'marketplace_connection_id'=c2::text;
 begin
  perform pitacco_private.marketplace_bind_order_v2(o,a,'ifood','production',shop_b,ext_a);
  raise exception 'Cross account order unexpectedly accepted';
 exception when raise_exception then
  if sqlerrm<>'Marketplace receipt scope mismatch' then raise; end if;
 end;
 begin
  perform pitacco_private.marketplace_bind_order_v2(o,b,'ifood','production',shop_a,ext_a);
  raise exception 'Cross store order unexpectedly accepted';
 exception when raise_exception then
  if sqlerrm<>'Marketplace connection unavailable' then raise; end if;
 end;
 update pitacco_private.marketplace_connections_v2 set state='paused' where id=c;
 assert pitacco_private.marketplace_bind_order_v2(o,a,'ifood','production',shop_a,ext_a)=previous;
 assert (select count(*) from pitacco_private.marketplace_order_identity_v2 where store_id=a)=2;
 assert not has_function_privilege('authenticated','pitacco_private.marketplace_bind_order_v2(uuid,uuid,text,text,text,text)','EXECUTE');
end $order_identity_test$;


do $ifood_intake_test$
declare
 a uuid:='d4090000-0000-4000-8000-000000000001';
 m uuid:='d4090000-0000-4000-8000-000000000002';
 e uuid:='d4090000-0000-4000-8000-000000000012';
 o uuid;
 result jsonb;
begin
 select id into o from public.orders where store_id=a and receipt->>'external_order_id'=e::text;
 assert o is not null;
 assert pitacco_private.marketplace_ifood_intake_v2(o,a,m,e) is null;
 insert into pitacco_private.marketplace_intake_rollout_v2(store_id,provider) values(a,'ifood');
 assert pitacco_private.marketplace_ifood_intake_v2(o,a,m,e) is null;
 update pitacco_private.marketplace_intake_rollout_v2 set enabled=true where store_id=a and provider='ifood';
 begin
  perform pitacco_private.marketplace_ifood_intake_v2(o,a,m,e);
  raise exception 'Unverified merchant unexpectedly admitted';
 exception when raise_exception then
  if sqlerrm<>'iFood merchant authorization unavailable' then raise; end if;
 end;
 insert into pitacco_private.ifood_merchants(merchant_id,store_id,test_only,enabled,credential)
 values(m,a,false,true,null);
 result:=pitacco_private.marketplace_ifood_intake_v2(o,a,m,e);
 assert result->'marketplace_identity'->>'name'='Marca B';
 update pitacco_private.ifood_merchants set enabled=false where merchant_id=m;
 begin
  perform pitacco_private.marketplace_ifood_intake_v2(o,a,m,e);
  raise exception 'Disabled merchant unexpectedly admitted';
 exception when raise_exception then
  if sqlerrm<>'iFood merchant authorization unavailable' then raise; end if;
 end;
 assert not has_function_privilege('authenticated','pitacco_private.marketplace_ifood_intake_v2(uuid,uuid,uuid,uuid)','EXECUTE');
 assert not has_function_privilege('service_role','pitacco_private.marketplace_ifood_intake_v2(uuid,uuid,uuid,uuid)','EXECUTE');
end $ifood_intake_test$;


do $food99_intake_test$
declare
 a uuid:='d4090000-0000-4000-8000-000000000001';
 app text:='9000000000000000010';
 appshop text:='fixture-99-secondary';
 shop text:='9000000000000000002';
 ext text:='9000000000000000012';
 c uuid; o uuid; result jsonb;
begin
 select id into c from pitacco_private.marketplace_connections_v2
  where store_id=a and provider='99food' and environment='production' and slot=2;
 perform pitacco_private.marketplace_brand_save_v2(a,c,null,'Marca 99 secundária','keep',null);
 insert into public.orders(store_id,channel,source,status,preparation_status,gross,request_id,receipt)
 values(a,'99Food','99food','pending','preparing',20,gen_random_uuid(),
  jsonb_build_object('external_order_id',ext,'provider_shop_id',shop,'provider_app_id',app,
   'provider_app_shop_id',appshop,'environment','production','is_test',false,'test',false,
   'provider_sandbox',false,'display_number','1234','total',20))
 returning id into o;
 assert pitacco_private.marketplace_99food_intake_v2(o,a,app,appshop,shop,ext) is null;
 insert into pitacco_private.marketplace_intake_rollout_v2(store_id,provider,enabled) values(a,'99food',true);
 insert into pitacco_private.marketplace_99food_scope_v2(connection_id,store_id,app_id,app_shop_id)
 values(c,a,app,appshop);
 begin
  perform pitacco_private.marketplace_99food_intake_v2(o,a,app,appshop,shop,ext);
  raise exception 'Disabled authorization unexpectedly admitted';
 exception when raise_exception then
  if sqlerrm<>'99Food merchant authorization unavailable' then raise; end if;
 end;
 update pitacco_private.marketplace_99food_scope_v2 set enabled=true where connection_id=c;
 result:=pitacco_private.marketplace_99food_intake_v2(o,a,app,appshop,shop,ext);
 assert result->'marketplace_identity'->>'name'='Marca 99 secundária';
 assert result->>'marketplace_connection_id'=c::text;
 begin
  perform pitacco_private.marketplace_99food_intake_v2(o,a,app,appshop,'9000000000000000001',ext);
  raise exception 'Wrong shop unexpectedly admitted';
 exception when raise_exception then
  if sqlerrm<>'99Food merchant authorization unavailable' then raise; end if;
 end;
 begin
  perform pitacco_private.marketplace_99food_intake_v2(o,a,app,'other-shop',shop,ext);
  raise exception 'Wrong app shop unexpectedly admitted';
 exception when raise_exception then
  if sqlerrm<>'99Food merchant authorization unavailable' then raise; end if;
 end;
 assert not has_function_privilege('authenticated','pitacco_private.marketplace_99food_intake_v2(uuid,uuid,text,text,text,text)','EXECUTE');
 assert not has_function_privilege('service_role','pitacco_private.marketplace_99food_intake_v2(uuid,uuid,text,text,text,text)','EXECUTE');
end $food99_intake_test$;


do $ifood_projection_test$
declare
 a uuid:='d4090000-0000-4000-8000-000000000001';
 m uuid:='d4090000-0000-4000-8000-000000000002';
 e uuid:=gen_random_uuid();
 event_id uuid:=gen_random_uuid();
 l uuid; o uuid; c uuid;
begin
 update pitacco_private.ifood_merchants set enabled=true where merchant_id=m;
 assert public.pitacco_ifood_central_enqueue(event_id,m,e,'PLACED',now(),true);
 select lease into l from public.pitacco_ifood_claim(event_id);
 assert l is not null;
 perform public.pitacco_ifood_complete(event_id,l,jsonb_build_object(
  'external_order_id',e,'merchant_id',m,'total',20,'created_at',now(),
  'display_number','1234','items','[]'::jsonb,'logistics','loja','address','Fixture'),false);
 select order_id into o from pitacco_private.ifood_order_links where external_id=e and merchant_id=m;
 assert o is not null;
 assert exists(select 1 from public.orders where id=o and not (receipt ? 'merchant_id') and receipt->'marketplace_identity'->>'name'='Marca B');
 begin
  perform pitacco_private.marketplace_ifood_project_new_order_v2(gen_random_uuid(),o,a,m,e);
  raise exception 'Missing durable event unexpectedly accepted';
 exception when raise_exception then
  if sqlerrm<>'iFood durable order link unavailable' then raise; end if;
 end;
 assert pitacco_private.marketplace_ifood_project_new_order_v2(event_id,o,a,m,e);
 select id into c from pitacco_private.marketplace_connections_v2 where store_id=a
  and provider='ifood' and environment='production' and slot=2;
 assert exists(select 1 from public.orders where id=o and gross=20 and status='pending'
  and receipt->>'marketplace_connection_id'=c::text
  and receipt->'marketplace_identity'->>'name'='Marca B');
 assert pitacco_private.marketplace_ifood_project_new_order_v2(event_id,o,a,m,e);
 assert (select count(*) from pitacco_private.marketplace_order_identity_v2 where order_id=o)=1;
 assert not has_function_privilege('authenticated','pitacco_private.marketplace_ifood_project_new_order_v2(uuid,uuid,uuid,uuid,uuid)','EXECUTE');
end $ifood_projection_test$;


do $food99_projection_test$
declare
 a uuid:='d4090000-0000-4000-8000-000000000001';
 app text:='9000000000000000010';
 appshop text:='fixture-99-secondary';
 shop text:='9000000000000000002';
 ext text:='9000000000000000012';
 digest text:=repeat('9',64);
 o uuid; req uuid;
begin
 select id,request_id into o,req from public.orders
 where store_id=a and source='99food' and receipt->>'external_order_id'=ext;
 assert o is not null;
 begin
  perform pitacco_private.marketplace_99food_project_new_order_v2(o,a,app,appshop,shop,ext,req,digest);
  raise exception 'Missing admission unexpectedly accepted';
 exception when raise_exception then
  if sqlerrm<>'99Food durable admission unavailable' then raise; end if;
 end;
 -- Synthetic admission record only; the live admission path still has its
 -- one-store restriction and is not activated by this fixture.
 insert into pitacco_private.food99_production_admissions(store_id,provider_order_id,request_id,order_id,event_digest)
 values(a,ext,req,o,digest);
 assert pitacco_private.marketplace_99food_project_new_order_v2(o,a,app,appshop,shop,ext,req,digest);
 assert exists(select 1 from public.orders where id=o and gross=20 and status='pending'
  and receipt->'marketplace_identity'->>'name'='Marca 99 secundária');
 assert pitacco_private.marketplace_99food_project_new_order_v2(o,a,app,appshop,shop,ext,req,digest);
 assert (select count(*) from pitacco_private.marketplace_order_identity_v2 where order_id=o)=1;
 begin
  perform pitacco_private.marketplace_99food_project_new_order_v2(o,a,app,appshop,shop,ext,req,repeat('8',64));
  raise exception 'Mismatched digest unexpectedly accepted';
 exception when raise_exception then
  if sqlerrm<>'99Food durable admission unavailable' then raise; end if;
 end;
end $food99_projection_test$;


-- Exercise the actual authenticated request RPC, not a simulated counter.
insert into auth.users(id,email) values('d4090000-0000-4000-8000-000000000099','multilojas-manager@example.invalid');
insert into public.store_members(store_id,user_id,role)
 values('d4090000-0000-4000-8000-000000000001','d4090000-0000-4000-8000-000000000099','gestor');
update pitacco_private.ifood_control set merchant_linking=true;
-- One existing connection already exists in the receipt test. Reserve two more.
set local role authenticated;
select set_config('request.jwt.claim.sub','d4090000-0000-4000-8000-000000000099',true);
do $ifood_capacity_test$
declare
 a uuid:='d4090000-0000-4000-8000-000000000001';
 m1 uuid:='d4090000-0000-4000-8000-000000000003';
 m2 uuid:='d4090000-0000-4000-8000-000000000004';
 m3 uuid:='d4090000-0000-4000-8000-000000000005';
 r1 uuid;
begin
 r1:=public.pitacco_ifood_central_request(a,m1);
 assert public.pitacco_ifood_central_request(a,m2) is not null;
 assert public.pitacco_ifood_central_request(a,m1)=r1;
 begin
  perform public.pitacco_ifood_central_request(a,m3);
  raise exception 'Fourth combined iFood slot unexpectedly accepted';
 exception when raise_exception then
  if sqlerrm<>'Limite de contas iFood atingido' then raise; end if;
 end;
end $ifood_capacity_test$;
reset role;
select set_config('request.jwt.claim.sub','',true);


do $legacy_ifood_test$
declare
 b uuid:='d4090000-0000-4000-8000-000000000002';
 m1 uuid:='d4090000-0000-4000-8000-000000000021';
 m2 uuid:='d4090000-0000-4000-8000-000000000022';
 m3 uuid:='d4090000-0000-4000-8000-000000000023';
 ids uuid[]; again uuid[]; original_revision uuid;
begin
 insert into pitacco_private.ifood_merchants(merchant_id,store_id,test_only,enabled,credential)
 values(m1,b,false,true,null);
 ids:=pitacco_private.marketplace_import_ifood_v2(b);
 assert cardinality(ids)=1;
 assert exists(select 1 from pitacco_private.marketplace_connections_v2
 where id=ids[1] and store_id=b and slot=1 and state='authorized');
 select revision into original_revision from pitacco_private.marketplace_brand_current_v2 where connection_id=ids[1];
 assert original_revision is not null;
 assert pitacco_private.marketplace_import_ifood_v2(b)=ids;
 insert into pitacco_private.ifood_merchants(merchant_id,store_id,test_only,enabled,credential)
 values(m2,b,false,false,null),(m3,b,false,true,null);
 begin
  perform pitacco_private.marketplace_import_ifood_v2(b);
  raise exception 'Ambiguous primary unexpectedly chosen';
 exception when raise_exception then
  if sqlerrm<>'Explicit iFood slot assignment required' then raise; end if;
 end;
 begin
  perform pitacco_private.marketplace_import_ifood_v2(b,array[m1,m2,m2]);
  raise exception 'Duplicate slot assignment unexpectedly accepted';
 exception when raise_exception then
  if sqlerrm<>'Legacy iFood slot assignment mismatch' then raise; end if;
 end;
 again:=pitacco_private.marketplace_import_ifood_v2(b,array[m1,m2,m3]);
 assert cardinality(again)=3 and again[1]=ids[1];
 assert exists(select 1 from pitacco_private.marketplace_connections_v2
 where id=again[2] and slot=2 and state='paused');
 assert exists(select 1 from pitacco_private.marketplace_connections_v2
 where id=again[3] and slot=3 and state='authorized');
 assert (select revision from pitacco_private.marketplace_brand_current_v2 where connection_id=ids[1])=original_revision;
 assert pitacco_private.marketplace_import_ifood_v2(b,array[m1,m2,m3])=again;
 assert (select count(*) from pitacco_private.ifood_merchants where store_id=b)=3;
 assert not exists(select 1 from pitacco_private.marketplace_intake_rollout_v2 where store_id=b and enabled);
 assert not has_function_privilege('authenticated','pitacco_private.marketplace_import_ifood_v2(uuid,uuid[])','EXECUTE');
end $legacy_ifood_test$;


do $legacy_food99_test$
declare
 s uuid:='8732707e-e0e4-47af-b930-3e7d2d9042b9';
 app text:='5764607618813790295';
 shop text:='5764608224175853542';
 c uuid; rev uuid; before_pilot jsonb;
begin
 insert into public.stores(id,name) values(s,'Synthetic legacy 99Food fixture');
 begin
  perform pitacco_private.marketplace_import_99food_v2(s,app,s::text,shop);
  raise exception 'Missing legacy pilot unexpectedly imported';
 exception when raise_exception then
  if sqlerrm<>'Legacy 99Food pilot unavailable' then raise; end if;
 end;
 insert into pitacco_private.food99_production_pilot(store_id,enabled,cutover_at)
 values(s,true,now()-interval '1 minute');
 select to_jsonb(p) into before_pilot from pitacco_private.food99_production_pilot p where store_id=s;
 begin
  perform pitacco_private.marketplace_import_99food_v2(s,app,s::text,'9000000000000000099');
  raise exception 'Wrong legacy shop unexpectedly imported';
 exception when raise_exception then
  if sqlerrm<>'Legacy 99Food scope mismatch' then raise; end if;
 end;
 c:=pitacco_private.marketplace_import_99food_v2(s,app,s::text,shop);
 assert exists(select 1 from pitacco_private.marketplace_connections_v2
  where id=c and store_id=s and slot=1 and state='authorized');
 assert exists(select 1 from pitacco_private.marketplace_99food_scope_v2
  where connection_id=c and store_id=s and app_id=app and app_shop_id=s::text and not enabled);
 select revision into rev from pitacco_private.marketplace_brand_current_v2 where connection_id=c;
 assert rev is not null;
 assert pitacco_private.marketplace_import_99food_v2(s,app,s::text,shop)=c;
 assert (select revision from pitacco_private.marketplace_brand_current_v2 where connection_id=c)=rev;
 assert (select to_jsonb(p) from pitacco_private.food99_production_pilot p where store_id=s)=before_pilot;
 assert not exists(select 1 from pitacco_private.marketplace_intake_rollout_v2 where store_id=s and enabled);
 assert not exists(select 1 from public.orders where store_id=s);
 assert not has_function_privilege('authenticated','pitacco_private.marketplace_import_99food_v2(uuid,text,text,text)','EXECUTE');
 assert not has_function_privilege('service_role','pitacco_private.marketplace_import_99food_v2(uuid,text,text,text)','EXECUTE');
end $legacy_food99_test$;


-- The completion wrapper must attach the identity without a second explicit
-- projection call. The preceding actual iFood fixture exercises that path.
do $wrapper_assert$
declare a uuid:='d4090000-0000-4000-8000-000000000001';
begin
 assert exists(select 1 from public.orders o
  join pitacco_private.ifood_order_links l on l.order_id=o.id
  join pitacco_private.marketplace_order_identity_v2 x on x.order_id=o.id
  where o.store_id=a and o.receipt->'marketplace_identity'->>'name'='Marca B');
end $wrapper_assert$;

set local role authenticated;
select set_config('request.jwt.claim.sub','d4090000-0000-4000-8000-000000000099',true);
do $account_inventory_test$
declare a uuid:='d4090000-0000-4000-8000-000000000001';
 b uuid:='d4090000-0000-4000-8000-000000000002';
 rows jsonb; c jsonb; next_revision uuid;
begin
 rows:=public.pitacco_marketplace_accounts_v2(a,'ifood');
 assert jsonb_array_length(rows)=3;
 c:=rows->1;
 assert c->>'name'='Marca B' and c->>'slot'='2';
 assert not (c?'credential') and not (c?'logo_sha256');
 next_revision:=public.pitacco_marketplace_brand_edit_v2(a,(c->>'id')::uuid,(c->>'revision')::uuid,'Marca B editada','keep');
 assert next_revision::text<>c->>'revision';
 assert public.pitacco_marketplace_accounts_v2(a,'ifood')->1->>'name'='Marca B editada';
 begin
  perform public.pitacco_marketplace_accounts_v2(b,'ifood');
  raise exception 'Cross store inventory unexpectedly allowed';
 exception when insufficient_privilege then null; end;
 begin
  perform public.pitacco_marketplace_brand_edit_v2(a,(c->>'id')::uuid,next_revision,'Logo inválido','replace');
  raise exception 'Unverified logo unexpectedly accepted';
 exception when raise_exception then
  if sqlerrm<>'Envio de logotipo indisponível' then raise; end if;
 end;
end $account_inventory_test$;
reset role;
select set_config('request.jwt.claim.sub','',true);


-- Account report is an analytical subdivision, not another financial ledger.
set local role authenticated;
select set_config('request.jwt.claim.sub','d4090000-0000-4000-8000-000000000099',true);
do $account_financial_test$
declare
 a uuid:='d4090000-0000-4000-8000-000000000001';
 b uuid:='d4090000-0000-4000-8000-000000000002';
 d date:=(now() at time zone 'America/Sao_Paulo')::date;
 rows jsonb;
begin
 rows:=public.pitacco_marketplace_account_report_v2(a,d-1,d+1);
 assert jsonb_typeof(rows)='array';
 assert exists(select 1 from jsonb_array_elements(rows) x where x->>'provider'='99food'
  and x->>'name'='Marca 99 secundária' and (x->>'pending')::numeric=20);
 assert exists(select 1 from jsonb_array_elements(rows) x where x->>'provider'='ifood' and x->>'name'='Marca B editada');
 begin
  perform public.pitacco_marketplace_account_report_v2(b,d,d);
  raise exception 'Cross store financial report unexpectedly allowed';
 exception when insufficient_privilege then null; end;
end $account_financial_test$;
reset role;
select set_config('request.jwt.claim.sub','',true);
-- Compare the sum of the analytical rows directly to the existing orders.
do $account_totals_test$
declare a uuid:='d4090000-0000-4000-8000-000000000001';
 d date:=(now() at time zone 'America/Sao_Paulo')::date;
 total numeric; report_total numeric; sold numeric; sold_report numeric; fees_total numeric; fees_report numeric;
begin
 select coalesce(sum(gross) filter(where status='pending'),0),coalesce(sum(gross) filter(where status in('accepted','historical')),0),
 coalesce(sum(fees) filter(where status in('accepted','historical')),0)
 into total,sold,fees_total from public.orders where store_id=a and source in ('ifood','99food')
  and created_at>=(d-1)::timestamp at time zone 'America/Sao_Paulo' and created_at<(d+2)::timestamp at time zone 'America/Sao_Paulo';
 perform set_config('request.jwt.claim.sub','d4090000-0000-4000-8000-000000000099',true);
 select coalesce(sum((x->>'pending')::numeric),0),coalesce(sum((x->>'sales')::numeric),0),coalesce(sum((x->>'fees')::numeric),0)
 into report_total,sold_report,fees_report from jsonb_array_elements(public.pitacco_marketplace_account_report_v2(a,d-1,d+1)) x;
 assert total=report_total and sold=sold_report and fees_total=fees_report;
end $account_totals_test$;
select set_config('request.jwt.claim.sub','',true);


do $logo_commit_test$
declare a uuid:='d4090000-0000-4000-8000-000000000001';
 actor uuid:='d4090000-0000-4000-8000-000000000099';
 c uuid; old_rev uuid; new_rev uuid; sha text:=repeat('e',64);
begin
 select m.id,cur.revision into c,old_rev from pitacco_private.marketplace_connections_v2 m
 join pitacco_private.marketplace_brand_current_v2 cur on cur.connection_id=m.id
 where m.store_id=a and m.provider='ifood' and m.slot=2 and m.environment='production';
 begin
  perform public.pitacco_marketplace_logo_commit_v2(actor,a,c,old_rev,'Marca com logo',sha,128);
  raise exception 'Missing object unexpectedly accepted';
 exception when raise_exception then if sqlerrm<>'Imagem não armazenada' then raise; end if; end;
 insert into storage.objects(id,bucket_id,name) values(gen_random_uuid(),'pitacco-marketplace-logos',
  'marketplace-logos/'||a::text||'/'||c::text||'/'||sha);
 new_rev:=public.pitacco_marketplace_logo_commit_v2(actor,a,c,old_rev,'Marca com logo',sha,128);
 assert exists(select 1 from pitacco_private.marketplace_brand_revisions_v2 where revision=new_rev and logo_sha256=sha);
 assert not has_function_privilege('authenticated','public.pitacco_marketplace_logo_commit_v2(uuid,uuid,uuid,uuid,text,text,integer)','EXECUTE');
 assert has_function_privilege('service_role','public.pitacco_marketplace_logo_commit_v2(uuid,uuid,uuid,uuid,text,text,integer)','EXECUTE');
 begin
  perform public.pitacco_marketplace_logo_commit_v2(gen_random_uuid(),a,c,new_rev,'Outra marca',sha,128);
  raise exception 'Unauthorized upload unexpectedly allowed';
 exception when insufficient_privilege then null; end;
end $logo_commit_test$;


do $new_onboarding_test$
declare
 s uuid:='d4090000-0000-4000-8000-000000000031';
 actor uuid:='d4090000-0000-4000-8000-000000000099';
 owner_id uuid:=gen_random_uuid();
 m1 uuid:='d4090000-0000-4000-8000-000000000032';
 m2 uuid:='d4090000-0000-4000-8000-000000000033';
 req uuid; c1 uuid; c2 uuid; c3 uuid; rev uuid;
begin
 insert into public.stores(id,name) values(s,'Synthetic onboarding fixture');
 insert into public.store_members(store_id,user_id,role) values(s,actor,'gestor');
 insert into auth.users(id,email) values(owner_id,owner_id::text||'@example.invalid');
 insert into pitacco_private.platform_owner(user_id) values(owner_id);
 insert into pitacco_private.ifood_merchants(merchant_id,store_id,test_only,enabled,credential) values(m1,s,false,true,null);
 perform pitacco_private.marketplace_import_ifood_v2(s);
 insert into pitacco_private.marketplace_intake_rollout_v2(store_id,provider) values(s,'ifood'),(s,'99food');
 perform set_config('request.jwt.claim.sub',actor::text,true);
 req:=public.pitacco_ifood_central_request(s,m2);
 perform set_config('request.jwt.claim.sub',owner_id::text,true);
 perform public.pitacco_owner_ifood_central_review(req,'awaiting');
 assert public.pitacco_ifood_central_approve(req,owner_id,m2,'Segunda conta iFood');
 assert exists(select 1 from pitacco_private.marketplace_connections_v2 where store_id=s and provider='ifood'
  and slot=2 and external_shop_id=m2::text and state='authorized');
 perform set_config('request.jwt.claim.sub',actor::text,true);
 c1:=public.pitacco_marketplace_99food_request_v2(s,'9000000000000000041');
 c2:=public.pitacco_marketplace_99food_request_v2(s,'9000000000000000042');
 c3:=public.pitacco_marketplace_99food_request_v2(s,'9000000000000000043');
 assert public.pitacco_marketplace_99food_request_v2(s,'9000000000000000042')=c2;
 assert (select count(*) from pitacco_private.marketplace_connections_v2 where store_id=s and provider='99food' and state='pending')=3;
 begin
  perform public.pitacco_marketplace_99food_request_v2(s,'9000000000000000044');
  raise exception 'Fourth 99Food slot unexpectedly accepted';
 exception when raise_exception then if sqlerrm<>'Limite de contas 99Food atingido' then raise; end if; end;
 rev:=pitacco_private.marketplace_99food_stage_verified_v2(s,c2,'9000000000000000050','synthetic-secondary','9000000000000000042','Marca 99');
 assert rev is not null and exists(select 1 from pitacco_private.marketplace_99food_scope_v2 where connection_id=c2 and not enabled);
 assert not exists(select 1 from pitacco_private.marketplace_intake_rollout_v2 where store_id=s and enabled);
 assert not has_function_privilege('authenticated','pitacco_private.marketplace_99food_stage_verified_v2(uuid,uuid,text,text,text,text)','EXECUTE');
end $new_onboarding_test$;
select set_config('request.jwt.claim.sub','',true);


-- Courier read never returns records to an unauthenticated or unassigned actor.
do $courier_brand_access$
begin
 assert not has_function_privilege('anon','public.pitacco_driver_marketplace_brands_v2()','EXECUTE');
 assert has_function_privilege('authenticated','public.pitacco_driver_marketplace_brands_v2()','EXECUTE');
 assert (select count(*) from public.pitacco_driver_marketplace_brands_v2())=0;
end $courier_brand_access$;


do $scoped_route_test$
declare a uuid:='d4090000-0000-4000-8000-000000000001';
 b uuid:='d4090000-0000-4000-8000-000000000002';
 o uuid; c uuid; route jsonb; d uuid; courier uuid;
 actor uuid:=gen_random_uuid(); other_actor uuid:=gen_random_uuid();
begin
 select id into o from public.orders where store_id=a and source='99food' and receipt->>'external_order_id'='9000000000000000012';
 select connection_id into c from pitacco_private.marketplace_order_identity_v2 where order_id=o;
 assert o is not null and c is not null;
 route:=pitacco_private.marketplace_99food_resolve_order_v2(o,a);
 assert route->>'connection_id'=c::text and route->>'store_id'=a::text and route->>'app_shop_id'='fixture-99-secondary';
 assert pitacco_private.marketplace_99food_resolve_order_v2(o,b) is null;
 update pitacco_private.marketplace_99food_scope_v2 set enabled=false where connection_id=c;
 assert pitacco_private.marketplace_99food_resolve_order_v2(o,a) is null;
 update pitacco_private.marketplace_99food_scope_v2 set enabled=true where connection_id=c;
 update pitacco_private.marketplace_intake_rollout_v2 set enabled=false where store_id=a and provider='99food';
 assert pitacco_private.marketplace_99food_resolve_order_v2(o,a) is null;
 update pitacco_private.marketplace_intake_rollout_v2 set enabled=true where store_id=a and provider='99food';
 insert into auth.users(id,email) values(actor,actor::text||'@example.invalid'),(other_actor,other_actor::text||'@example.invalid');
 insert into public.couriers(user_id,name,fleet_type,store_id,active,available)
 values(actor,'Scoped courier fixture','propria',a,true,true) returning id into courier;
 -- Synthetic isolated fixture; the actual dispatch flow has its own guard.
 -- Only assert lookup of an unrelated actor and non-existent delivery here;
 -- actual assigned-delivery positive test belongs to the scoped mutation fixture.
 assert pitacco_private.marketplace_99food_resolve_delivery_v2(gen_random_uuid(),actor) is null;
 assert pitacco_private.marketplace_99food_resolve_delivery_v2(gen_random_uuid(),other_actor) is null;
 assert not has_function_privilege('authenticated','pitacco_private.marketplace_99food_resolve_order_v2(uuid,uuid)','EXECUTE');
 assert not has_function_privilege('authenticated','pitacco_private.marketplace_99food_resolve_delivery_v2(uuid,uuid)','EXECUTE');
end $scoped_route_test$;


do $scoped_admission_rehearsal$
declare
 a uuid:='d4090000-0000-4000-8000-000000000001';
 u uuid:='d4090000-0000-4000-8000-000000000099';
 c uuid; i integer; r jsonb; n jsonb; result jsonb; q uuid; o uuid; rev text; terms jsonb;
 ts bigint:=floor(extract(epoch from clock_timestamp()))::bigint;
 base jsonb:='{"source":"99food","environment":"production","is_test":false,"test":false,"provider_sandbox":false,"provider_app_id":"5764607618813790295","provider_shop_id":"5764608224175853542","provider_app_shop_id":"8732707e-e0e4-47af-b930-3e7d2d9042b9","external_order_id":"9000000000000000001","display_number":"12","external_order_number":"12","provider_status":100,"logistics":"loja","customer":"Cliente sintético","address":"Endereço sintético","provider_dispatch":{"latitude":-22.74,"longitude":-43.42},"items":[{"name":"Item","quantity":2,"unit_price":14,"total":30,"modifiers":[{"name":"Complemento","quantity":1,"unit_price":1,"total":2,"modifiers":[]}]}],"subtotal":30,"discount":0,"delivery_fee_customer":3,"provider_service_fee":1.5,"total":34.5,"payment":"CASH","payment_status":"pending","payment_on_delivery":true,"collect_on_delivery":true,"amount_to_collect":34.5,"change_for":50,"provider_payment_review":false,"provider_settlement_unverified":true}'::jsonb;
begin
 select revision into rev from public.pitacco_plan_catalog_signal where singleton;
 select x into terms from pitacco_private.plan_catalog_versions v0 cross join lateral jsonb_array_elements(v0.plans) x where v0.revision=rev and x->>'code'='free';
 insert into pitacco_private.commercial_contracts(store_id,revision,plan_code,effective_from,terms,assigned_by)
 values(a,rev,'free',(now() at time zone 'America/Sao_Paulo')::date-7,terms,u);
 for i in 1..3 loop
  select id into c from pitacco_private.marketplace_connections_v2 where store_id=a and provider='99food' and environment='production' and slot=i;
  if i<>2 then
   perform pitacco_private.marketplace_99food_stage_verified_v2(a,c,'9000000000000000010','fixture-admission-'||i,
    (9000000000000000000+i)::text,'Marca ensaio '||i);
  end if;
  update pitacco_private.marketplace_99food_scope_v2 set enabled=true where connection_id=c;
  insert into pitacco_private.marketplace_99food_runtime_v2(connection_id,cutover_at) values(c,now()-interval '1 minute');
  select base||jsonb_build_object('provider_app_id',s.app_id,'provider_shop_id',m.external_shop_id,
   'provider_app_shop_id',s.app_shop_id,'external_order_id',(9000000000000000100+i)::text)
   into r from pitacco_private.marketplace_99food_scope_v2 s join pitacco_private.marketplace_connections_v2 m on m.id=s.connection_id where s.connection_id=c;
  q:=gen_random_uuid();
  begin
   perform pitacco_private.marketplace_99food_admit_v2(c,a,q,repeat(i::text,64),ts,r);
   raise exception 'Disabled scoped admission unexpectedly accepted';
  exception when raise_exception then if sqlerrm<>'99FOOD_SCOPED_ADMISSION_DISABLED' then raise;end if;end;
  update pitacco_private.marketplace_99food_runtime_v2 set admission_enabled=true where connection_id=c;
  begin
   perform pitacco_private.marketplace_99food_admit_v2(c,a,q,repeat(i::text,64),ts,r||'{"provider_shop_id":"1"}'::jsonb);
   raise exception 'Wrong shop unexpectedly admitted';
  exception when raise_exception then if sqlerrm<>'99FOOD_PRODUCTION_RECEIPT' then raise;end if;end;
  begin
   perform pitacco_private.marketplace_99food_admit_v2(c,a,q,repeat(i::text,64),ts,r||'{"amount_to_collect":1}'::jsonb);
   raise exception 'Wrong payment unexpectedly admitted';
  exception when raise_exception then if sqlerrm<>'99FOOD_PRODUCTION_PAYMENT' then raise;end if;end;
  result:=pitacco_private.marketplace_99food_admit_v2(c,a,q,repeat(i::text,64),ts,r);
  assert result->>'status'='admitted';
  o:=(result->>'order_id')::uuid;
  assert (select gross=34.5 and status='pending' and receipt->>'marketplace_connection_id'=c::text from public.orders where id=o);
  assert pitacco_private.marketplace_99food_admit_v2(c,a,q,repeat(i::text,64),ts,r)->>'status'='duplicate';
  assert not exists(select 1 from public.deliveries where order_id=o);
  assert not exists(select 1 from public.print_jobs where order_id=o);
  if i=3 then
   begin
    perform pitacco_private.marketplace_99food_admit_v2(c,a,gen_random_uuid(),repeat('f',64),ts,r||'{"external_order_id":"9000000000000000101"}'::jsonb);
    raise exception 'Cross-account duplicate unexpectedly accepted';
   exception when raise_exception then if sqlerrm<>'99FOOD_PRODUCTION_REQUEST_CONFLICT' then raise;end if;end;
   n:=(r-'provider_dispatch'-'change_for')||'{"logistics":"marketplace","external_order_id":"9000000000000000022","display_number":"22","external_order_number":"22","address":"","items":[{"name":"Produto","quantity":1,"unit_price":39.90,"total":39.90,"modifiers":[]}],"subtotal":39.90,"discount":19.95,"delivery_fee_discount":4.99,"provider_store_charged_delivery":4.99,"provider_merchant_rule_basis":9.97,"provider_merchant_rule_basis_kind":"products_minus_item_and_delivery_discounts_minus_store_freight","provider_customer_total_unknown":true,"provider_customer_total":null,"total":null,"payment":"PIX","payment_status":"paid","payment_online":true,"amount_to_collect":0,"collect_on_delivery":false,"payment_on_delivery":false}'::jsonb;
   n:=n||'{"external_order_id":"9000000000000000199"}'::jsonb;
   begin
    perform pitacco_private.marketplace_99food_admit_v2(c,a,gen_random_uuid(),repeat('f',64),ts,n);
    raise exception 'Native gate bypassed';
   exception when raise_exception then if sqlerrm<>'99FOOD_NATIVE_ADMISSION_DISABLED' then raise;end if;end;
   update pitacco_private.marketplace_99food_runtime_v2 set native_enabled=true where connection_id=c;
   result:=pitacco_private.marketplace_99food_admit_v2(c,a,gen_random_uuid(),repeat('f',64),ts,n);
   o:=(result->>'order_id')::uuid;
   assert (select gross=9.97 and receipt->'total'='null'::jsonb and receipt->'amount_to_collect'='0'::jsonb from public.orders where id=o);
   assert (select pitacco_private.commission_product_base_by_source('99food',receipt)=997 from public.orders where id=o);
   update pitacco_private.marketplace_99food_scope_v2 set enabled=false where connection_id=c;
   assert (select pitacco_private.commission_product_base_by_source('99food',receipt)=997 from public.orders where id=o);
  end if;
 end loop;
 assert (select count(*) from public.orders where store_id=a and receipt->>'external_order_id' in ('9000000000000000101','9000000000000000102','9000000000000000103'))=3;
 assert not has_function_privilege('authenticated','pitacco_private.marketplace_99food_admit_v2(uuid,uuid,uuid,text,bigint,jsonb)','EXECUTE');
end $scoped_admission_rehearsal$;



-- Verified receipt parity with the installed production admission hotfix.
do $verified_own_rehearsal$
declare a uuid:='d4090000-0000-4000-8000-000000000001'; c uuid; r jsonb; q uuid; o uuid; result jsonb; ts bigint:=floor(extract(epoch from clock_timestamp()))::bigint;
begin
 select x.connection_id,p.receipt-'marketplace_identity'-'marketplace_connection_id' into c,r
 from public.orders p join pitacco_private.marketplace_order_identity_v2 x on x.order_id=p.id
 where p.store_id=a and p.receipt->>'external_order_id'='9000000000000000101';
 assert c is not null;
 r:=r||'{"external_order_id":"9000000000000000251","provider_status":100,"provider_verified_own":true,"provider_pay_channel":"153","provider_original_payment_time":"0","payment_online":false,"discount":5,"total":29.5,"amount_to_collect":29.5}'::jsonb;
 q:=gen_random_uuid();
 result:=pitacco_private.marketplace_99food_admit_v2(c,a,q,repeat('b',64),ts,r);
 assert result->>'status'='admitted';
 o:=(result->>'order_id')::uuid;
 assert (select gross=29.5 and receipt->>'marketplace_connection_id'=c::text from public.orders where id=o);
 assert (select pitacco_private.commission_product_base_by_source('99food',receipt)=2500 from public.orders where id=o);
 begin
  perform pitacco_private.marketplace_99food_admit_v2(c,a,gen_random_uuid(),repeat('c',64),ts,r||'{"external_order_id":"9000000000000000252","provider_pay_channel":"1"}'::jsonb);
  raise exception 'Unverified channel accepted';
 exception when raise_exception then if sqlerrm<>'99FOOD_OFFLINE_OWN_REVIEW' then raise;end if;end;
 r:=(r-'change_for')||jsonb_build_object('external_order_id','9000000000000000253','provider_paid_own_verified',true,'provider_status',200,
 'provider_recovery_observed_epoch',ts::text,'provider_original_payment_time',ts::text,'provider_pay_channel','212','payment','PIX','payment_status','paid',
 'payment_online',true,'payment_on_delivery',false,'collect_on_delivery',false,'amount_to_collect',0);
 result:=pitacco_private.marketplace_99food_admit_v2(c,a,gen_random_uuid(),repeat('d',64),ts,r);
 assert result->>'status'='admitted';
 o:=(result->>'order_id')::uuid;
 assert (select status='accepted' and preparation_status='preparing' and receipt->'provider_recovered_accepted'='true'::jsonb and receipt->'amount_to_collect'='0'::jsonb from public.orders where id=o);
 assert not exists(select 1 from public.deliveries where order_id=o);
 assert not exists(select 1 from public.print_jobs where order_id=o);
 begin
  perform pitacco_private.marketplace_99food_admit_v2(c,a,gen_random_uuid(),repeat('e',64),ts,r||jsonb_build_object('external_order_id','9000000000000000254','provider_recovery_observed_epoch',(ts-300)::text));
  raise exception 'Stale recovery accepted';
 exception when raise_exception then if sqlerrm<>'99FOOD_PRODUCTION_EVENT' then raise;end if;end;
end $verified_own_rehearsal$;

-- Actual journal, print fanout, readiness, and cancellation (no provider POST).
do $scoped_actions_rehearsal$
declare a uuid:='d4090000-0000-4000-8000-000000000001';
 actor uuid:='d4090000-0000-4000-8000-000000000099';
 c uuid; other_c uuid; o uuid; q uuid; req uuid; i integer; ext text;
 ts bigint:=floor(extract(epoch from clock_timestamp()))::bigint;
begin
 insert into public.print_sectors(store_id,sector,printer,width,copies,enabled,sources)
 values(a,'multilojas-fixture','CI',80,1,true,array['99food']::text[]);
 for i in 1..3 loop
  ext:=(9000000000000000100+i)::text;
  select id,request_id into o,req from public.orders where store_id=a and receipt->>'external_order_id'=ext;
  select connection_id into c from pitacco_private.marketplace_order_identity_v2 where order_id=o;
  select id into other_c from pitacco_private.marketplace_connections_v2
   where store_id=a and provider='99food' and environment='production' and id<>c limit 1;
  update pitacco_private.marketplace_99food_scope_v2 set enabled=true where connection_id=c;
  perform set_config('request.jwt.claim.sub',actor::text,true);
  assert public.pitacco_99food_production_capabilities(a,array[o])='[]'::jsonb;
  update pitacco_private.marketplace_99food_runtime_v2 set actions_enabled=true,print_enabled=true,delivery_enabled=true where connection_id=c;
  assert public.pitacco_99food_production_capabilities(a,array[o])=jsonb_build_array(o);
  assert public.pitacco_99food_production_request(o,'confirm')->>'status'='queued';
  select id into q from pitacco_private.food99_production_actions where order_id=o and action='confirm';
  -- External accept must preserve the unsent journal, never fabricate a POST.
  begin
   assert pitacco_private.marketplace_99food_external_stage_v2(other_c,a,ext,req,200,ts)='not_admitted';
   assert pitacco_private.marketplace_99food_external_stage_v2(c,a,ext,req,400,ts)='review_stage';
   assert pitacco_private.marketplace_99food_external_stage_v2(c,a,ext,req,200,ts)='advance_confirm';
   assert pitacco_private.marketplace_99food_external_stage_v2(c,a,ext,req,200,ts)='duplicate';
   assert (select status='accepted' and receipt->'provider_external_accept_reconciled'='true'::jsonb from public.orders where id=o);
   assert (select state='review' and reserved_at is null and acknowledged_at is null from pitacco_private.food99_production_actions where id=q);
   assert not exists(select 1 from public.deliveries where order_id=o);
   raise sqlstate 'P4091' using message='rollback external accept rehearsal';
  exception when sqlstate 'P4091' then null;end;
  assert not pitacco_private.marketplace_99food_action_reserve_v2(q,other_c,a);
  assert pitacco_private.marketplace_99food_action_reserve_v2(q,c,a);
  assert not pitacco_private.marketplace_99food_action_reserve_v2(q,c,a);
  assert pitacco_private.marketplace_99food_external_stage_v2(c,a,ext,req,200,ts)='review_journal';
  assert not pitacco_private.marketplace_99food_action_record_v2(q,other_c,a,'acknowledged',0);
  assert pitacco_private.marketplace_99food_action_record_v2(q,c,a,'acknowledged',0);
  assert not pitacco_private.marketplace_99food_action_commit_v2(q,other_c,a,200);
  assert pitacco_private.marketplace_99food_action_commit_v2(q,c,a,200);
  assert (select count(*)=1 from public.print_jobs where order_id=o and receipt->>'marketplace_connection_id'=c::text);
  assert public.pitacco_99food_production_request(o,'ready')->>'status'='queued';
  select id into q from pitacco_private.food99_production_actions where order_id=o and action='ready';
  assert pitacco_private.marketplace_99food_action_reserve_v2(q,c,a);
  assert pitacco_private.marketplace_99food_action_record_v2(q,c,a,'acknowledged',0);
  assert pitacco_private.marketplace_99food_action_commit_v2(q,c,a,200);
  assert (select count(*)=1 from public.deliveries where order_id=o and status='pendente' and requires_delivery_code);
  if i=3 then
   assert pitacco_private.marketplace_99food_reconcile_cancel_v2(other_c,a,ext,req,921,ts)->>'status'='not_admitted';
   assert pitacco_private.marketplace_99food_reconcile_cancel_v2(c,a,ext,req,921,ts)->>'status'='cancelled';
   assert (select status='cancelled' from public.orders where id=o);
   assert (select status='cancelada' from public.deliveries where order_id=o);
  end if;
 end loop;
 perform set_config('request.jwt.claim.sub','',true);
end $scoped_actions_rehearsal$;


do $scoped_native_rehearsal$
declare a uuid:='d4090000-0000-4000-8000-000000000001';
 actor uuid:='d4090000-0000-4000-8000-000000000099';
 c uuid; other_c uuid; o uuid; req uuid; status jsonb; ts bigint:=floor(extract(epoch from clock_timestamp()))::bigint;
 ext text:='9000000000000000199';
begin
 select id,request_id into o,req from public.orders where store_id=a and receipt->>'external_order_id'=ext;
 select connection_id into c from pitacco_private.marketplace_order_identity_v2 where order_id=o;
 select id into other_c from pitacco_private.marketplace_connections_v2 where store_id=a and provider='99food' and environment='production' and id<>c limit 1;
 assert pitacco_private.marketplace_99food_complete_native_v2(c,a,ext,req,ts,ts)='disabled';
 update pitacco_private.marketplace_99food_runtime_v2 set partner_enabled=true where connection_id=c;
 assert pitacco_private.marketplace_99food_record_partner_v2(c,a,ext,req,ts,140,400,ts)='advance';
 assert (select p.status='accepted' and p.preparation_status='ready' and p.receipt->'provider_external_accept_reconciled'='true'::jsonb from public.orders p where p.id=o);
 assert (select count(*)=1 from public.operation_audit where order_id=o and action='99food_production_external_accept_reconciled');
 assert not exists(select 1 from public.deliveries where order_id=o);
 assert pitacco_private.marketplace_99food_record_rider_v2(c,a,ext,req,ts,140,400,ts,'Synthetic rider','21000000000')='advance';
 update pitacco_private.marketplace_99food_runtime_v2 set native_enabled=true,partner_enabled=true where connection_id=other_c;
 assert pitacco_private.marketplace_99food_record_partner_v2(other_c,a,ext,req,ts,140,400,ts)='not_admitted';
 perform set_config('request.jwt.claim.sub',actor::text,true);
 status:=public.pitacco_99food_partner_statuses(a,array[o]);
 assert status->0->>'rider_name'='Synthetic rider';
 assert pitacco_private.marketplace_99food_complete_native_v2(c,a,ext,req,ts,ts)='advance';
 assert (select gross=9.97 and preparation_status='completed' and receipt->'provider_status'='600'::jsonb from public.orders where id=o);
 assert not exists(select 1 from public.deliveries where order_id=o);
 assert pitacco_private.marketplace_99food_complete_native_v2(c,a,ext,req,ts,ts)='duplicate';
 perform set_config('request.jwt.claim.sub','',true);
end $scoped_native_rehearsal$;



do $unreconciled_finance_guard$
declare a uuid:='d4090000-0000-4000-8000-000000000001'; c uuid; r jsonb; ts bigint:=floor(extract(epoch from clock_timestamp()))::bigint;
begin
 select x.connection_id,p.receipt-'marketplace_identity'-'marketplace_connection_id' into c,r
 from public.orders p join pitacco_private.marketplace_order_identity_v2 x on x.order_id=p.id
 where p.store_id=a and p.receipt->>'external_order_id'='9000000000000000101';
 assert c is not null;
 r:=r||'{"provider_finance_state":"unreconciled","external_order_id":"9000000000000000259","provider_status":100}'::jsonb;
 assert pitacco_private.commission_product_base_by_source('99food',r) is null,'no speculative commission';
 assert pitacco_private.commission_product_base_by_source('proprio','{"subtotal":30,"discount":5}')=2500,'own unchanged';
 assert pitacco_private.commission_product_base_by_source('ifood','{"subtotal":30,"discount":8,"delivery_fee_discount":3,"delivery_fee_original":3}')=2500,'iFood freight discount not double-counted';
 begin
  perform pitacco_private.marketplace_99food_admit_v2(c,a,gen_random_uuid(),repeat('a',64),ts,r);
  raise exception 'Unreconciled admission unexpectedly accepted';
 exception when raise_exception then if sqlerrm<>'99FOOD_SCOPED_UNRECONCILED_NOT_ENABLED' then raise;end if;end;
 assert not exists(select 1 from public.orders where store_id=a and receipt->>'external_order_id'='9000000000000000259');
end $unreconciled_finance_guard$;

do $owner_diag_test$
declare a uuid:='d4090000-0000-4000-8000-000000000001';
 actor uuid:='d4090000-0000-4000-8000-000000000099';
 owner_id uuid; result jsonb;
begin
 select user_id into owner_id from pitacco_private.platform_owner limit 1;
 perform set_config('request.jwt.claim.sub',actor::text,true);
 begin
  perform public.pitacco_owner_marketplace_diagnostics_v2(a,'99food');
  raise exception 'Merchant unexpectedly accessed owner diagnostics';
 exception when insufficient_privilege then null;end;
 perform set_config('request.jwt.claim.sub',owner_id::text,true);
 result:=public.pitacco_owner_marketplace_diagnostics_v2(a,'99food');
 assert jsonb_array_length(result->'accounts')=3;
 assert (result->'accounts'->0->>'slot')='1';
 assert not (result->'accounts'->0?'credential') and not (result->'accounts'->0?'token');
 assert jsonb_array_length(public.pitacco_owner_marketplace_diagnostics_v2(a,'ifood')->'accounts')=3;
 assert not has_function_privilege('anon','public.pitacco_owner_marketplace_diagnostics_v2(uuid,text)','EXECUTE');
 perform set_config('request.jwt.claim.sub','',true);
end $owner_diag_test$;

do $reprint_snapshot_test$
declare a uuid:='d4090000-0000-4000-8000-000000000001';
 actor uuid:='d4090000-0000-4000-8000-000000000099';
 c uuid; o uuid; original jsonb; current_revision uuid; old_count bigint;
 req uuid:=gen_random_uuid();
begin
 select id,receipt into o,original from public.orders where store_id=a and receipt->>'external_order_id'='9000000000000000101';
 c:=(original->>'marketplace_connection_id')::uuid;
 select revision into current_revision from pitacco_private.marketplace_brand_current_v2 where connection_id=c;
 perform pitacco_private.marketplace_brand_save_v2(a,c,current_revision,'Marca alterada depois da venda','remove',null);
 select count(*) into old_count from public.print_jobs where order_id=o;
 perform set_config('request.jwt.claim.sub',actor::text,true);
 perform public.reprint_order(o,req,'Ensaio reimpressão multilojas');
 assert (select count(*) from public.print_jobs where order_id=o)>old_count;
 assert exists(select 1 from public.print_jobs where order_id=o and request_id=req and receipt->'marketplace_identity'=original->'marketplace_identity');
 assert not exists(select 1 from public.print_jobs where order_id=o and receipt->'marketplace_identity'->>'name'='Marca alterada depois da venda');
 perform set_config('request.jwt.claim.sub','',true);
end $reprint_snapshot_test$;

rollback;
