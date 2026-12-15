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
  foreach rel in array array['marketplace_connections_v2','marketplace_brand_revisions_v2','marketplace_order_identity_v2'] loop
   assert not has_table_privilege(role_name,'pitacco_private.'||rel,'SELECT,INSERT,UPDATE,DELETE');
  end loop;
 end loop;
end $$;
rollback;
