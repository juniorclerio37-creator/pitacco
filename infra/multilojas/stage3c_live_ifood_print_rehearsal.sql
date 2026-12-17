-- CLONE ONLY. Preserve exact live iFood definitions and original RPC OIDs.
SET LOCAL plpgsql.check_asserts=on;
DO $pre$
BEGIN
 IF current_setting('pitacco.multilojas_rehearsal',true) IS DISTINCT FROM 'isolated'
 OR EXISTS(SELECT 1 FROM public.orders)
 OR EXISTS(SELECT 1 FROM pitacco_private.marketplace_connections_v2)
 OR (SELECT count(*) FROM pg_constraint WHERE conname='multilojas_stage2_hold' AND convalidated)<>3
 THEN RAISE EXCEPTION 'EMPTY_ISOLATED_CLONE_REQUIRED'; END IF;
END $pre$;
CREATE TEMP TABLE ml_ifood_before ON COMMIT DROP AS
SELECT p.oid,pg_get_functiondef(p.oid) AS definition,p.proowner,p.proacl,p.prosecdef,p.proconfig
FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
WHERE n.nspname IN ('public','pitacco_private') AND p.prokind='f';
DO $copy$
DECLARE r record; def text; copied text; oldheader text; newheader text;
BEGIN
 FOR r IN SELECT * FROM (VALUES
 ('public.pitacco_ifood_complete(uuid,uuid,jsonb,boolean)','ee6f0148f4aee83114134adbbd975b3b','pitacco_ifood_complete','ifood_complete_live_core_v2'),
 ('public.pitacco_ifood_central_approve(uuid,uuid,uuid,text)','ed8dd2e556de86487c940968a414c78a','pitacco_ifood_central_approve','ifood_approve_live_core_v2'),
 ('public.pitacco_ifood_central_request(uuid,uuid)','36cac037728f3ee946f52c01331a39da','pitacco_ifood_central_request',NULL)
 ) v(signature,hash,oldname,newname) LOOP
 SELECT pg_get_functiondef(to_regprocedure(r.signature)) INTO def;
 IF md5(def) IS DISTINCT FROM r.hash THEN RAISE EXCEPTION 'LIVE_IFOOD_CHANGED: %',r.signature; END IF;
 IF (SELECT proowner FROM pg_proc WHERE oid=to_regprocedure(r.signature)) IS DISTINCT FROM current_user::regrole::oid THEN RAISE EXCEPTION 'LIVE_IFOOD_OWNER_CHANGED: %',r.signature; END IF;
 IF r.newname IS NOT NULL THEN
  oldheader:='CREATE OR REPLACE FUNCTION public.'||r.oldname||'(';
  newheader:='CREATE OR REPLACE FUNCTION pitacco_private.'||r.newname||'(';
  IF left(def,length(oldheader))<>oldheader THEN RAISE EXCEPTION 'LIVE_IFOOD_HEADER_CHANGED'; END IF;
  copied:=newheader||substr(def,length(oldheader)+1);
  EXECUTE copied;
  RAISE NOTICE 'LIVE_IFOOD_BODY_PRESERVED: %',r.oldname;
 END IF;
 END LOOP;
END $copy$;
REVOKE ALL ON FUNCTION pitacco_private.ifood_complete_live_core_v2(uuid,uuid,jsonb,boolean) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION pitacco_private.ifood_approve_live_core_v2(uuid,uuid,uuid,text) FROM PUBLIC,anon,authenticated,service_role;
do $ifood_capacity_patch$
declare
 definition text;
 old_guard constant text:=' if (select count(*) from pitacco_private.ifood_central_requests where store_id=p_store and state in (''pending'',''awaiting'') and merchant_id<>p_merchant)>=3 then raise exception ''Limite de solicitações pendentes atingido''; end if;';
 new_guard constant text:=' if (select count(*) from (
  select merchant_id from pitacco_private.ifood_merchants where store_id=p_store and not test_only and merchant_id<>p_merchant
  union
  select merchant_id from pitacco_private.ifood_central_requests where store_id=p_store and state in (''pending'',''awaiting'') and merchant_id<>p_merchant
 ) occupied)>=3 then raise exception ''Limite de contas iFood atingido''; end if;';
begin
 select pg_get_functiondef('public.pitacco_ifood_central_request(uuid,uuid)'::regprocedure) into definition;
 if strpos(definition,old_guard)=0 or strpos(definition,'perform 1 from public.stores where id=p_store for update;')=0 then
  raise exception 'IFOOD_CAPACITY_BASELINE_CHANGED';
 end if;
 execute replace(definition,old_guard,new_guard);
end $ifood_capacity_patch$;
create or replace function public.pitacco_ifood_complete(p_event uuid,p_lease uuid,p_order jsonb,p_test boolean)
 returns void language plpgsql security definer set search_path='' as $ifood_complete_multilojas$
declare
 e pitacco_private.ifood_events%rowtype;
 s uuid; o uuid; new_link boolean:=false; r jsonb;
begin
 if p_test is false and p_order is not null then
  select * into e from pitacco_private.ifood_events where id=p_event and lease=p_lease and done_at is null for update;
  if found then
   select m.store_id into s from pitacco_private.ifood_merchants m
    where m.merchant_id=e.merchant_id and m.enabled and not m.test_only;
   if exists(select 1 from pitacco_private.marketplace_intake_rollout_v2
    where store_id=s and provider='ifood' and enabled) then
    perform pg_advisory_xact_lock(hashtextextended('ifood-order:'||e.order_id::text,0));
    new_link:=not exists(select 1 from pitacco_private.ifood_order_links where external_id=e.order_id);
   end if;
  end if;
 end if;
 perform pitacco_private.ifood_complete_live_core_v2(p_event,p_lease,p_order,p_test);
 if new_link then
  select l.order_id into o from pitacco_private.ifood_order_links l
   where l.external_id=e.order_id and l.merchant_id=e.merchant_id;
  if o is not null then
   if not pitacco_private.marketplace_ifood_project_new_order_v2(p_event,o,s,e.merchant_id,e.order_id) then
    raise exception 'iFood new order projection unavailable';
   end if;
   select receipt into r from public.orders where id=o and store_id=s;
   -- These jobs belong only to the newly inserted order and are not visible
   -- to a spooler until the transaction commits. Preserve sector/copy/payment.
   update public.print_jobs j set receipt=coalesce(j.receipt,'{}'::jsonb)||
    jsonb_build_object('marketplace_connection_id',r->'marketplace_connection_id','marketplace_identity',r->'marketplace_identity'),
    receipt_text=case when left(coalesce(j.receipt_text,''),length(r->'marketplace_identity'->>'name')+1)=(r->'marketplace_identity'->>'name')||chr(10) then j.receipt_text else (r->'marketplace_identity'->>'name')||chr(10)||coalesce(j.receipt_text,'') end
    where j.order_id=o and j.store_id=s;
  end if;
 end if;
end $ifood_complete_multilojas$;

create or replace function public.pitacco_ifood_central_approve(p_request uuid,p_actor uuid,p_merchant uuid,p_provider_name text)
returns boolean language plpgsql security definer set search_path='' as $ifood_approve$
declare approved boolean; s uuid;
begin
 approved:=pitacco_private.ifood_approve_live_core_v2(p_request,p_actor,p_merchant,p_provider_name);
 if approved is true then
  select store_id into s from pitacco_private.ifood_central_requests where id=p_request and merchant_id=p_merchant and state='active';
  if exists(select 1 from pitacco_private.marketplace_intake_rollout_v2 where store_id=s and provider='ifood') then
   perform pitacco_private.marketplace_register_ifood_v2(s,p_merchant,p_provider_name);
  end if;
 end if;
 return approved;
end $ifood_approve$;

DO $post$
BEGIN
 IF EXISTS(SELECT 1 FROM pg_temp.ml_ifood_before b LEFT JOIN pg_proc p ON p.oid=b.oid
 WHERE p.oid IS NULL OR p.proowner IS DISTINCT FROM b.proowner OR p.proacl IS DISTINCT FROM b.proacl
 OR p.prosecdef IS DISTINCT FROM b.prosecdef OR p.proconfig IS DISTINCT FROM b.proconfig
 OR (p.oid NOT IN ('public.pitacco_ifood_complete(uuid,uuid,jsonb,boolean)'::regprocedure,'public.pitacco_ifood_central_approve(uuid,uuid,uuid,text)'::regprocedure,'public.pitacco_ifood_central_request(uuid,uuid)'::regprocedure)
 AND pg_get_functiondef(p.oid) IS DISTINCT FROM b.definition))
 THEN RAISE EXCEPTION 'UNEXPECTED_IFOOD_FUNCTION_CHANGE'; END IF;
 IF has_function_privilege('authenticated','pitacco_private.ifood_complete_live_core_v2(uuid,uuid,jsonb,boolean)','EXECUTE')
 OR has_function_privilege('service_role','pitacco_private.ifood_approve_live_core_v2(uuid,uuid,uuid,text)','EXECUTE')
 THEN RAISE EXCEPTION 'CORE_EXPOSED'; END IF;
END $post$;
create or replace function pitacco_private.marketplace_print_snapshot_v2()
returns trigger language plpgsql security definer set search_path='' as $print_snapshot$
declare snapshot jsonb; n text; rev uuid; logo text;
begin
 select r.name,r.revision,r.logo_sha256 into n,rev,logo
 from pitacco_private.marketplace_order_identity_v2 x
 join pitacco_private.marketplace_brand_revisions_v2 r on r.revision=x.brand_revision and r.connection_id=x.connection_id
 where x.order_id=new.order_id and x.store_id=new.store_id and x.environment='production';
 if not found then return new;end if;
 select jsonb_build_object('marketplace_connection_id',x.connection_id,
 'marketplace_identity',jsonb_build_object('connection_id',x.connection_id,'provider',x.provider,'name',n,
 'logo_revision',case when logo is not null then rev::text else null end))
 into snapshot from pitacco_private.marketplace_order_identity_v2 x where x.order_id=new.order_id and x.store_id=new.store_id;
 new.receipt:=coalesce(new.receipt,'{}'::jsonb)||snapshot;
 if left(coalesce(new.receipt_text,''),length(n)+1)<>n||chr(10) then
  new.receipt_text:=n||chr(10)||coalesce(new.receipt_text,'');
 end if;
 return new;
end $print_snapshot$;
revoke all on function pitacco_private.marketplace_print_snapshot_v2() from public,anon,authenticated,service_role;
drop trigger if exists marketplace_print_snapshot_v2 on public.print_jobs;
create trigger marketplace_print_snapshot_v2 before insert on public.print_jobs
for each row execute function pitacco_private.marketplace_print_snapshot_v2();
SELECT 'IFOOD_LIVE_SCOPE_AND_PRINT_REHEARSAL_OK' AS result;
