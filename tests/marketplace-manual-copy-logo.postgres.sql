\set ON_ERROR_STOP on
CREATE ROLE anon; CREATE ROLE authenticated; CREATE ROLE service_role;
CREATE SCHEMA auth; CREATE SCHEMA pitacco_private;
CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS $$ SELECT nullif(current_setting('request.jwt.claim.sub',true),'')::uuid $$;
CREATE FUNCTION public.is_store_manager(s uuid) RETURNS boolean LANGUAGE sql STABLE AS $$ SELECT auth.uid()='10000000-0000-4000-8000-000000000001'::uuid AND s='20000000-0000-4000-8000-000000000001'::uuid $$;
CREATE TABLE public.orders(id uuid PRIMARY KEY,store_id uuid,source text,status text,receipt jsonb);
CREATE TABLE pitacco_private.marketplace_order_identity_v2(order_id uuid,store_id uuid,provider text,environment text,connection_id uuid,brand_revision uuid);
CREATE TABLE pitacco_private.marketplace_brand_revisions_v2(revision uuid,connection_id uuid,store_id uuid,provider text,environment text,logo_sha256 text);
CREATE TABLE pitacco_private.marketplace_logo_assets_v2(connection_id uuid,store_id uuid,provider text,environment text,sha256 text,mime text,size_bytes int);
\ir ../docs/sql/marketplace-manual-copy-logo-v2.sql
\ir ../docs/sql/marketplace-manual-copy-logo-v2.sql
BEGIN;
INSERT INTO public.orders VALUES
 ('30000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001','99food','accepted','{"environment":"production","marketplace_connection_id":"40000000-0000-4000-8000-000000000001","marketplace_identity":{"connection_id":"40000000-0000-4000-8000-000000000001","provider":"99food","logo_revision":"50000000-0000-4000-8000-000000000001"}}'),
 ('30000000-0000-4000-8000-000000000002','20000000-0000-4000-8000-000000000001','99food','cancelled','{"environment":"production","marketplace_connection_id":"40000000-0000-4000-8000-000000000001","marketplace_identity":{"connection_id":"40000000-0000-4000-8000-000000000001","provider":"99food","logo_revision":"50000000-0000-4000-8000-000000000001"}}'),
 ('30000000-0000-4000-8000-000000000003','20000000-0000-4000-8000-000000000001','ifood','accepted','{"marketplace_connection_id":"40000000-0000-4000-8000-000000000002","marketplace_identity":{"connection_id":"40000000-0000-4000-8000-000000000002","provider":"ifood","logo_revision":"50000000-0000-4000-8000-000000000003"}}'),
 ('30000000-0000-4000-8000-000000000004','20000000-0000-4000-8000-000000000002','99food','accepted','{"environment":"production","marketplace_connection_id":"40000000-0000-4000-8000-000000000003","marketplace_identity":{"connection_id":"40000000-0000-4000-8000-000000000003","provider":"99food","logo_revision":"50000000-0000-4000-8000-000000000004"}}');
INSERT INTO pitacco_private.marketplace_order_identity_v2 VALUES
 ('30000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001','99food','production','40000000-0000-4000-8000-000000000001','50000000-0000-4000-8000-000000000001'),
 ('30000000-0000-4000-8000-000000000002','20000000-0000-4000-8000-000000000001','99food','production','40000000-0000-4000-8000-000000000001','50000000-0000-4000-8000-000000000001'),
 ('30000000-0000-4000-8000-000000000003','20000000-0000-4000-8000-000000000001','ifood','production','40000000-0000-4000-8000-000000000002','50000000-0000-4000-8000-000000000003');
INSERT INTO pitacco_private.marketplace_brand_revisions_v2 VALUES
 ('50000000-0000-4000-8000-000000000001','40000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001','99food','production',repeat('a',64)),
 ('50000000-0000-4000-8000-000000000002','40000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001','99food','production',repeat('b',64)),
 ('50000000-0000-4000-8000-000000000003','40000000-0000-4000-8000-000000000002','20000000-0000-4000-8000-000000000001','ifood','production',repeat('c',64));
INSERT INTO pitacco_private.marketplace_logo_assets_v2
 SELECT connection_id,store_id,provider,environment,logo_sha256,'image/jpeg',50 FROM pitacco_private.marketplace_brand_revisions_v2;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000001',true);
DO $test$
DECLARE s uuid:='20000000-0000-4000-8000-000000000001';
 o uuid:='30000000-0000-4000-8000-000000000001';
 c uuid:='40000000-0000-4000-8000-000000000001';
 r uuid:='50000000-0000-4000-8000-000000000001';
 a jsonb;
BEGIN
 a:=public.pitacco_marketplace_order_logo_v2(s,o,c,r);
 IF a->>'sha256' IS DISTINCT FROM repeat('a',64) THEN RAISE EXCEPTION 'Original revision unavailable'; END IF;
 a:=public.pitacco_marketplace_order_logo_v2(s,'30000000-0000-4000-8000-000000000003','40000000-0000-4000-8000-000000000002','50000000-0000-4000-8000-000000000003');
 IF a->>'sha256' IS DISTINCT FROM repeat('c',64) THEN RAISE EXCEPTION 'iFood order denied'; END IF;
 IF public.pitacco_marketplace_order_logo_v2(s,o,c,'50000000-0000-4000-8000-000000000002') IS NOT NULL
 OR public.pitacco_marketplace_order_logo_v2(s,o,'40000000-0000-4000-8000-000000000002','50000000-0000-4000-8000-000000000003') IS NOT NULL
 OR public.pitacco_marketplace_order_logo_v2(s,'30000000-0000-4000-8000-000000000002',c,r) IS NOT NULL
 OR public.pitacco_marketplace_order_logo_v2(s,'30000000-0000-4000-8000-000000000004',c,r) IS NOT NULL
 THEN RAISE EXCEPTION 'Wrong order / account / revision / state allowed'; END IF;
 BEGIN PERFORM public.pitacco_marketplace_order_logo_v2('20000000-0000-4000-8000-000000000002',o,c,r);
  RAISE EXCEPTION 'Cross-store access';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 IF has_function_privilege('anon','public.pitacco_marketplace_order_logo_v2(uuid,uuid,uuid,uuid)','EXECUTE')
 THEN RAISE EXCEPTION 'Anonymous access'; END IF;
 PERFORM set_config('request.jwt.claim.sub','',true);
 BEGIN PERFORM public.pitacco_marketplace_order_logo_v2(s,o,c,r);
  RAISE EXCEPTION 'Unauthenticated access';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $test$;
ROLLBACK;
\echo MARKETPLACE_MANUAL_LOGO_ORDER_BOUND_OK
