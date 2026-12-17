-- #409 stage 2: dormant scoped routines, no activation.
-- Source: 4f5ffd7fb17060910929facbe68d23502b0e375b. Excludes replacements/wrappers of legacy routines,
-- shared-table triggers and API grants. Run only with psql -X -1 -v ON_ERROR_STOP=1.
-- Stage 3 must reconcile legacy routines, install triggers, restore reviewed API
-- grants and explicitly remove the temporary hold constraints before enrollment.
SET LOCAL lock_timeout='3s';
SET LOCAL statement_timeout='60s';
SET LOCAL plpgsql.check_asserts=on;
SELECT pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('pitacco-multilojas-stage1',0));
DO $pre$
BEGIN
 IF to_regclass('pitacco_private.marketplace_connections_v2') IS NULL
 OR to_regclass('pitacco_private.marketplace_99food_scope_v2') IS NULL
 OR to_regclass('pitacco_private.marketplace_99food_runtime_v2') IS NOT NULL
 OR NOT EXISTS(SELECT 1 FROM storage.buckets WHERE id='pitacco-marketplace-logos' AND NOT public)
 THEN RAISE EXCEPTION 'STAGE1_REQUIRED_STAGE2_MUST_BE_ABSENT'; END IF;
 IF EXISTS(SELECT 1 FROM pitacco_private.marketplace_connections_v2)
 OR EXISTS(SELECT 1 FROM pitacco_private.marketplace_intake_rollout_v2)
 OR EXISTS(SELECT 1 FROM pitacco_private.marketplace_99food_scope_v2)
 OR EXISTS(SELECT 1 FROM pitacco_private.marketplace_order_identity_v2)
 THEN RAISE EXCEPTION 'EXISTING_MULTILOJAS_STATE_REQUIRES_REVIEW'; END IF;
END $pre$;
CREATE TEMP TABLE ml_stage2_functions_before ON COMMIT DROP AS
SELECT p.oid,md5(pg_get_functiondef(p.oid)) AS body,p.proowner,p.proacl
FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
WHERE n.nspname IN ('public','pitacco_private','storage') AND p.prokind IN ('f','p');
CREATE TEMP TABLE ml_stage2_triggers_before ON COMMIT DROP AS
SELECT t.oid,md5(pg_get_triggerdef(t.oid)) AS body,t.tgenabled
FROM pg_trigger t JOIN pg_class c ON c.oid=t.tgrelid
JOIN pg_namespace n ON n.oid=c.relnamespace
WHERE n.nspname IN ('public','pitacco_private','storage') AND NOT t.tgisinternal;


-- Source: schema_candidate.sql lines 437-554
create function pitacco_private.marketplace_import_ifood_v2(
 p_store uuid,p_ordered_merchants uuid[] default null
) returns uuid[] language plpgsql security invoker set search_path='' as $import_ifood$
declare
 known uuid[]; chosen uuid[]; merchant uuid; i integer;
 c pitacco_private.marketplace_connections_v2%rowtype;
 m pitacco_private.ifood_merchants%rowtype;
 ids uuid[]:=array[]::uuid[]; brand text; store_name text;
begin
 select name into store_name from public.stores where id=p_store for update;
 if not found then raise exception 'Marketplace store unavailable'; end if;
 perform 1 from pitacco_private.ifood_merchants where store_id=p_store for share;
 select coalesce(array_agg(merchant_id order by merchant_id),array[]::uuid[]) into known
 from pitacco_private.ifood_merchants where store_id=p_store and not test_only;
 if cardinality(known)>3 then raise exception 'Legacy iFood capacity conflict'; end if;
 if p_ordered_merchants is null then
  if cardinality(known)>1 then raise exception 'Explicit iFood slot assignment required'; end if;
  chosen:=known;
 else
  chosen:=p_ordered_merchants;
  if coalesce(array_ndims(chosen),1)<>1 or cardinality(chosen)<>cardinality(known)
   or exists(select 1 from unnest(chosen) x where x is null)
   or (select count(distinct x) from unnest(chosen) x)<>cardinality(chosen)
   or not (known @> chosen and chosen @> known) then
    raise exception 'Legacy iFood slot assignment mismatch';
  end if;
 end if;
 if exists(select 1 from pitacco_private.marketplace_connections_v2 x
   where x.store_id=p_store and x.provider='ifood' and x.environment='production'
    and x.state<>'retired' and not exists(select 1 from unnest(chosen) y where y::text=x.external_shop_id)) then
  raise exception 'Existing iFood mapping conflict';
 end if;
 i:=0;
 foreach merchant in array chosen loop
  i:=i+1;
  select * into strict m from pitacco_private.ifood_merchants
   where store_id=p_store and merchant_id=merchant and not test_only;
  select * into c from pitacco_private.marketplace_connections_v2
   where provider='ifood' and environment='production' and external_shop_id=merchant::text;
  if found then
   if c.store_id<>p_store or c.slot<>i or c.state not in ('authorized','paused') then
    raise exception 'Existing iFood mapping conflict';
   end if;
  else
   insert into pitacco_private.marketplace_connections_v2(store_id,provider,environment,external_shop_id,slot,state)
   values(p_store,'ifood','production',merchant::text,i,case when m.enabled then 'authorized' else 'paused' end)
   returning * into c;
  end if;
  if not exists(select 1 from pitacco_private.marketplace_brand_current_v2 where connection_id=c.id) then
   select nullif(btrim(regexp_replace(provider_name,'[[:cntrl:]]',' ','g')),'') into brand
    from pitacco_private.ifood_central_requests
    where store_id=p_store and merchant_id=merchant and state='active';
   if brand is null and i=1 then brand:=nullif(btrim(regexp_replace(store_name,'[[:cntrl:]]',' ','g')),''); end if;
   brand:=left(coalesce(brand,'iFood - '||merchant::text),200);
   perform pitacco_private.marketplace_brand_save_v2(p_store,c.id,null,brand,'keep',null);
  end if;
  ids:=array_append(ids,c.id);
 end loop;
 return ids;
end $import_ifood$;
revoke all on function pitacco_private.marketplace_import_ifood_v2(uuid,uuid[])
 from public,anon,authenticated,service_role;

-- Preserve the sole existing 99Food production pilot as slot 1. This is a
-- metadata-only import, not a new provider authorization. The caller must
-- attest that the exact legacy credential binding was independently verified.
-- Never copy secrets, enable the rollout, or change the current pilot.
create function pitacco_private.marketplace_import_99food_v2(
 p_store uuid,p_app text,p_app_shop text,p_shop text
) returns uuid language plpgsql security invoker set search_path='' as $import_food99$
declare
 c pitacco_private.marketplace_connections_v2%rowtype;
 legacy_enabled boolean; brand text;
begin
 if p_store is distinct from '8732707e-e0e4-47af-b930-3e7d2d9042b9'::uuid
  or p_app is distinct from '5764607618813790295'
  or p_app_shop is distinct from p_store::text
  or p_shop is distinct from '5764608224175853542' then
  raise exception 'Legacy 99Food scope mismatch';
 end if;
 select name into brand from public.stores where id=p_store for update;
 if not found then raise exception 'Marketplace store unavailable'; end if;
 select enabled into legacy_enabled from pitacco_private.food99_production_pilot
 where store_id=p_store for share;
 if not found then raise exception 'Legacy 99Food pilot unavailable'; end if;
 select * into c from pitacco_private.marketplace_connections_v2
 where provider='99food' and environment='production' and external_shop_id=p_shop;
 if found then
  if c.store_id<>p_store or c.slot<>1 or c.state not in ('authorized','paused') then
   raise exception 'Existing 99Food mapping conflict';
  end if;
 else
  if exists(select 1 from pitacco_private.marketplace_connections_v2
   where store_id=p_store and provider='99food' and environment='production'
    and slot=1 and state<>'retired') then
   raise exception 'Existing 99Food primary slot conflict';
  end if;
  insert into pitacco_private.marketplace_connections_v2
   (store_id,provider,environment,external_shop_id,slot,state)
  values(p_store,'99food','production',p_shop,1,
   case when legacy_enabled then 'authorized' else 'paused' end)
  returning * into c;
 end if;
 insert into pitacco_private.marketplace_99food_scope_v2
  (connection_id,store_id,app_id,app_shop_id,enabled)
 values(c.id,p_store,p_app,p_app_shop,false) on conflict(connection_id) do nothing;
 if not exists(select 1 from pitacco_private.marketplace_99food_scope_v2
  where connection_id=c.id and store_id=p_store and app_id=p_app and app_shop_id=p_app_shop) then
  raise exception 'Existing 99Food authorization mapping conflict';
 end if;
 if not exists(select 1 from pitacco_private.marketplace_brand_current_v2 where connection_id=c.id) then
  brand:=left(coalesce(nullif(btrim(regexp_replace(brand,'[[:cntrl:]]',' ','g')),''),'99Food'),200);
  perform pitacco_private.marketplace_brand_save_v2(p_store,c.id,null,brand,'keep',null);
 end if;
 return c.id;
end $import_food99$;
revoke all on function pitacco_private.marketplace_import_99food_v2(uuid,text,text,text)
 from public,anon,authenticated,service_role;

-- Source: schema_candidate.sql lines 624-786
-- Read-only manager-facing inventory. Return null before provisioning,
-- so installed legacy clients and stores are not treated as activated.
create function public.pitacco_marketplace_accounts_v2(p_store uuid,p_provider text)
 returns jsonb language plpgsql stable security definer set search_path='' as $accounts_read$
begin
 if auth.uid() is null or not public.is_store_manager(p_store) then raise exception 'Sem permissão' using errcode='42501'; end if;
 if p_provider not in ('ifood','99food') or p_provider is null then raise exception 'Canal inválido'; end if;
 if not exists(select 1 from pitacco_private.marketplace_intake_rollout_v2
  where store_id=p_store and provider=p_provider) then return null; end if;
 return coalesce((select jsonb_agg(jsonb_build_object('id',c.id,'store_id',c.store_id,
  'provider',c.provider,'slot',c.slot,'state',c.state,'external_shop_id',c.external_shop_id,
  'revision',r.revision,'name',r.name,'has_logo',r.logo_sha256 is not null) order by c.slot)
 from pitacco_private.marketplace_connections_v2 c
 left join pitacco_private.marketplace_brand_current_v2 cur on cur.connection_id=c.id
 left join pitacco_private.marketplace_brand_revisions_v2 r on r.revision=cur.revision
 where c.store_id=p_store and c.provider=p_provider and c.environment='production' and c.state<>'retired'),'[]'::jsonb);
end $accounts_read$;
revoke all on function public.pitacco_marketplace_accounts_v2(uuid,text) from public,anon,authenticated,service_role;

-- Name/removal endpoint. No arbitrary logo hash or URL may be supplied by
-- the manager. Physical upload remains a separate verified server workflow.
create function public.pitacco_marketplace_brand_edit_v2(
 p_store uuid,p_connection uuid,p_expected uuid,p_name text,p_logo_action text
) returns uuid language plpgsql security definer set search_path='' as $brand_edit$
declare c pitacco_private.marketplace_connections_v2%rowtype;
begin
 if auth.uid() is null or not public.is_store_manager(p_store) then raise exception 'Sem permissão' using errcode='42501'; end if;
 select * into c from pitacco_private.marketplace_connections_v2 where id=p_connection and store_id=p_store
  and environment='production' and state in ('authorized','paused') for update;
 if not found or not exists(select 1 from pitacco_private.marketplace_intake_rollout_v2
   where store_id=p_store and provider=c.provider) then raise exception 'Conta indisponível'; end if;
 if p_logo_action is null or p_logo_action not in ('keep','remove') then raise exception 'Envio de logotipo indisponível'; end if;
 if p_expected is null then raise exception 'Revisão obrigatória'; end if;
 return pitacco_private.marketplace_brand_save_v2(p_store,p_connection,p_expected,p_name,p_logo_action,null);
end $brand_edit$;
revoke all on function public.pitacco_marketplace_brand_edit_v2(uuid,uuid,uuid,text,text) from public,anon,authenticated,service_role;

-- Supplementary account breakdown. Use the same registered gross/fees/status
-- as the period report; do not add a cash receipt, commission, or payout.
-- Unmapped historical orders stay explicitly unassigned, never guessed.
create function public.pitacco_marketplace_account_report_v2(p_store uuid,p_start date,p_end date)
returns jsonb language plpgsql stable security definer set search_path='' as $account_report$
declare from_at timestamptz; until_at timestamptz;
begin
 if auth.uid() is null or not public.is_store_manager(p_store) then raise exception 'Sem permissão' using errcode='42501'; end if;
 if p_start is null or p_end is null or p_end<p_start or p_end-p_start>365 then raise exception 'Informe um período de até 366 dias'; end if;
 if not exists(select 1 from pitacco_private.marketplace_intake_rollout_v2 where store_id=p_store) then return null; end if;
 from_at:=p_start::timestamp at time zone 'America/Sao_Paulo';
 until_at:=(p_end+1)::timestamp at time zone 'America/Sao_Paulo';
 return coalesce((select jsonb_agg(to_jsonb(t) order by t.provider,t.name,t.connection_id) from (
 select o.source::text as provider,x.connection_id,
  coalesce(max(cur_brand.name),max(hist_brand.name),'Histórico sem conta identificada') as name,
  count(*) filter(where o.status in ('accepted','historical')) as sales_count,
  coalesce(sum(o.gross) filter(where o.status in ('accepted','historical')),0) as sales,
  coalesce(sum(o.fees) filter(where o.status in ('accepted','historical')),0) as fees,
  count(*) filter(where o.status='pending') as pending_count,
  coalesce(sum(o.gross) filter(where o.status='pending'),0) as pending
 from public.orders o
 left join pitacco_private.marketplace_order_identity_v2 x on x.order_id=o.id and x.store_id=o.store_id and x.provider=o.source::text
 left join pitacco_private.marketplace_brand_revisions_v2 hist_brand on hist_brand.revision=x.brand_revision
 left join pitacco_private.marketplace_brand_current_v2 cur on cur.connection_id=x.connection_id
 left join pitacco_private.marketplace_brand_revisions_v2 cur_brand on cur_brand.revision=cur.revision
 where o.store_id=p_store and o.source in ('ifood','99food')
  and o.status in ('accepted','historical','pending') and o.created_at>=from_at and o.created_at<until_at
 group by o.source,x.connection_id
 ) t),'[]'::jsonb);
end $account_report$;
revoke all on function public.pitacco_marketplace_account_report_v2(uuid,date,date) from public,anon,authenticated,service_role;

-- JPEG is used by the actual bounded server-side codec, already available
-- in the self-hosted Edge runtime. Preserve existing PNG assets.
update storage.buckets set allowed_mime_types=array['image/png','image/jpeg']::text[]
 where id='pitacco-marketplace-logos';
-- Backend-only commit. The edge function authenticates the actor, decodes the
-- pixels and verifies persisted bytes before invoking this narrow RPC.
create function public.pitacco_marketplace_logo_commit_v2(
 p_actor uuid,p_store uuid,p_connection uuid,p_expected uuid,p_name text,p_sha text,p_size integer
) returns uuid language plpgsql security definer set search_path='' as $logo_commit$
declare c pitacco_private.marketplace_connections_v2%rowtype;
begin
 if p_actor is null or not (
   exists(select 1 from public.store_members m where m.store_id=p_store and m.user_id=p_actor and m.role='gestor')
   or exists(select 1 from pitacco_private.platform_owner po where po.user_id=p_actor)
 ) then raise exception 'Sem permissão' using errcode='42501'; end if;
 if p_expected is null or p_sha is null or p_sha !~ '^[a-f0-9]{64}$' or p_size is null or p_size not between 4 and 1048576 then
  raise exception 'Imagem inválida'; end if;
 select * into c from pitacco_private.marketplace_connections_v2 where id=p_connection and store_id=p_store
  and environment='production' and state in ('authorized','paused') for update;
 if not found or not exists(select 1 from pitacco_private.marketplace_intake_rollout_v2
  where store_id=p_store and provider=c.provider) then raise exception 'Conta indisponível'; end if;
 if not exists(select 1 from storage.objects where bucket_id='pitacco-marketplace-logos'
  and name='marketplace-logos/'||p_store::text||'/'||p_connection::text||'/'||p_sha) then
  raise exception 'Imagem não armazenada'; end if;
 insert into pitacco_private.marketplace_logo_assets_v2(connection_id,store_id,provider,environment,sha256,mime,size_bytes)
 values(c.id,c.store_id,c.provider,c.environment,p_sha,'image/jpeg',p_size)
 on conflict(connection_id,sha256) do nothing;
 if not exists(select 1 from pitacco_private.marketplace_logo_assets_v2 where connection_id=c.id and sha256=p_sha
  and mime='image/jpeg' and size_bytes=p_size) then raise exception 'Imagem conflitante'; end if;
 return pitacco_private.marketplace_brand_save_v2(p_store,c.id,p_expected,p_name,'replace',p_sha);
end $logo_commit$;
revoke all on function public.pitacco_marketplace_logo_commit_v2(uuid,uuid,uuid,uuid,text,text,integer)
 from public,anon,authenticated,service_role;

-- Read the immutable logo only for a print job belonging to the authenticated
-- store manager; do not accept a storage path or digest from the browser.
create function public.pitacco_marketplace_print_logo_v2(p_store uuid,p_job uuid,p_connection uuid,p_revision uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $logo_read$
begin
 if auth.uid() is null or not public.is_store_manager(p_store) then raise exception 'Sem permissão' using errcode='42501'; end if;
 return (select jsonb_build_object('sha256',r.logo_sha256,'mime',a.mime,'size_bytes',a.size_bytes)
  from public.print_jobs j
  join pitacco_private.marketplace_order_identity_v2 x on x.order_id=j.order_id and x.store_id=j.store_id
  join pitacco_private.marketplace_brand_revisions_v2 r on r.revision=x.brand_revision and r.connection_id=x.connection_id
  join pitacco_private.marketplace_logo_assets_v2 a on a.connection_id=x.connection_id and a.sha256=r.logo_sha256
  where j.id=p_job and j.store_id=p_store and x.connection_id=p_connection and x.brand_revision=p_revision
   and j.receipt->>'marketplace_connection_id'=p_connection::text
   and j.receipt->'marketplace_identity'->>'logo_revision'=p_revision::text);
end $logo_read$;
revoke all on function public.pitacco_marketplace_print_logo_v2(uuid,uuid,uuid,uuid) from public,anon,authenticated,service_role;

-- Attach a newly verified iFood approval to a stable slot. The old approval
-- has already verified the official authorization, owner and store manager.
-- Do not silently invent missing legacy slot assignments.
create function pitacco_private.marketplace_register_ifood_v2(p_store uuid,p_merchant uuid,p_name text)
returns uuid language plpgsql security invoker set search_path='' as $ifood_register$
declare c pitacco_private.marketplace_connections_v2%rowtype; next_slot smallint; name text;
begin
 perform 1 from public.stores where id=p_store for update;
 if not found then raise exception 'Loja indisponível'; end if;
 if not exists(select 1 from pitacco_private.ifood_merchants where store_id=p_store and merchant_id=p_merchant
  and enabled and not test_only and credential is null) then raise exception 'Vínculo iFood indisponível'; end if;
 if exists(select 1 from pitacco_private.ifood_merchants m where m.store_id=p_store and not m.test_only
  and m.merchant_id<>p_merchant and not exists(select 1 from pitacco_private.marketplace_connections_v2 x
   where x.store_id=p_store and x.provider='ifood' and x.environment='production'
    and x.external_shop_id=m.merchant_id::text and x.state in ('authorized','paused'))) then
  raise exception 'Migração das contas iFood existentes necessária';
 end if;
 select * into c from pitacco_private.marketplace_connections_v2 where provider='ifood'
  and environment='production' and external_shop_id=p_merchant::text;
 if found then
  if c.store_id<>p_store or c.state='retired' then raise exception 'Identidade iFood conflitante'; end if;
  update pitacco_private.marketplace_connections_v2 set state='authorized' where id=c.id;
 else
  select min(n)::smallint into next_slot from generate_series(1,3) n where not exists(
   select 1 from pitacco_private.marketplace_connections_v2 x where x.store_id=p_store and x.provider='ifood'
    and x.environment='production' and x.state<>'retired' and x.slot=n);
  if next_slot is null then raise exception 'Limite de contas iFood atingido'; end if;
  insert into pitacco_private.marketplace_connections_v2(store_id,provider,environment,external_shop_id,slot,state)
   values(p_store,'ifood','production',p_merchant::text,next_slot,'authorized') returning * into c;
 end if;
 if not exists(select 1 from pitacco_private.marketplace_brand_current_v2 where connection_id=c.id) then
  name:=left(coalesce(nullif(btrim(regexp_replace(p_name,'[[:cntrl:]]',' ','g')),''),'iFood - '||p_merchant::text),200);
  perform pitacco_private.marketplace_brand_save_v2(p_store,c.id,null,name,'keep',null);
 end if;
 return c.id;
end $ifood_register$;
revoke all on function pitacco_private.marketplace_register_ifood_v2(uuid,uuid,text) from public,anon,authenticated,service_role;


-- Source: schema_candidate.sql lines 805-944

-- Manager request reserves one of three 99Food slots. It is NOT a provider
-- authorization, never stores credentials, and never enables an event receiver.
create function public.pitacco_marketplace_99food_request_v2(p_store uuid,p_shop text)
returns uuid language plpgsql security definer set search_path='' as $food99_request$
declare c pitacco_private.marketplace_connections_v2%rowtype; next_slot smallint;
begin
 if auth.uid() is null or not public.is_store_manager(p_store) then raise exception 'Sem permissão' using errcode='42501'; end if;
 if p_shop is null or p_shop !~ '^[1-9][0-9]{0,18}$' then raise exception 'Identificador da 99Food inválido'; end if;
 if p_shop::numeric>9223372036854775807 then raise exception 'Identificador da 99Food inválido'; end if;
 perform 1 from public.stores where id=p_store for update;
 if not found or not exists(select 1 from pitacco_private.marketplace_intake_rollout_v2 where store_id=p_store and provider='99food') then
  raise exception 'Cadastro 99Food indisponível'; end if;
 select * into c from pitacco_private.marketplace_connections_v2 where provider='99food' and environment='production' and external_shop_id=p_shop;
 if found then
  if c.store_id<>p_store or c.state='retired' then raise exception 'Identificador indisponível'; end if;
  return c.id;
 end if;
 select min(n)::smallint into next_slot from generate_series(1,3) n where not exists(
  select 1 from pitacco_private.marketplace_connections_v2 x where x.store_id=p_store and x.provider='99food'
   and x.environment='production' and x.state<>'retired' and x.slot=n);
 if next_slot is null then raise exception 'Limite de contas 99Food atingido'; end if;
 insert into pitacco_private.marketplace_connections_v2(store_id,provider,environment,external_shop_id,slot,state)
 values(p_store,'99food','production',p_shop,next_slot,'pending') returning * into c;
 return c.id;
exception when unique_violation then raise exception 'Identificador ou vaga indisponível';
end $food99_request$;
revoke all on function public.pitacco_marketplace_99food_request_v2(uuid,text) from public,anon,authenticated,service_role;

-- Host-only metadata staging after independently verifying authorization with
-- the provider. New scopes deliberately stay disabled until all workers,
-- cancellations, renewals, logistics and finance support the exact binding.
create function pitacco_private.marketplace_99food_stage_verified_v2(
 p_store uuid,p_connection uuid,p_app text,p_app_shop text,p_shop text,p_name text
) returns uuid language plpgsql security invoker set search_path='' as $food99_stage$
declare c pitacco_private.marketplace_connections_v2%rowtype; rev uuid; name text;
begin
 select * into c from pitacco_private.marketplace_connections_v2 where id=p_connection and store_id=p_store
  and provider='99food' and environment='production' and external_shop_id=p_shop and state in ('pending','authorized','paused') for update;
 if not found then raise exception 'Conta 99Food indisponível'; end if;
 if p_app is null or p_app !~ '^[1-9][0-9]{0,18}$' or p_app_shop is null or length(p_app_shop) not between 1 and 200
  or p_app_shop<>btrim(p_app_shop) then raise exception 'Autorização 99Food inválida'; end if;
 if p_app::numeric>9223372036854775807 then raise exception 'Autorização 99Food inválida'; end if;
 insert into pitacco_private.marketplace_99food_scope_v2(connection_id,store_id,app_id,app_shop_id,enabled)
 values(c.id,p_store,p_app,p_app_shop,false) on conflict(connection_id) do nothing;
 if not exists(select 1 from pitacco_private.marketplace_99food_scope_v2 where connection_id=c.id and store_id=p_store
  and app_id=p_app and app_shop_id=p_app_shop) then raise exception 'Autorização 99Food conflitante'; end if;
 if c.state='pending' then update pitacco_private.marketplace_connections_v2 set state='authorized' where id=c.id; end if;
 select revision into rev from pitacco_private.marketplace_brand_current_v2 where connection_id=c.id;
 if rev is null then
  name:=left(coalesce(nullif(btrim(regexp_replace(p_name,'[[:cntrl:]]',' ','g')),''),'99Food - '||p_shop),200);
  rev:=pitacco_private.marketplace_brand_save_v2(p_store,c.id,null,name,'keep',null);
 end if;
 return rev;
end $food99_stage$;
revoke all on function pitacco_private.marketplace_99food_stage_verified_v2(uuid,uuid,text,text,text,text) from public,anon,authenticated,service_role;

-- Return only the immutable commercial name of orders currently assigned
-- to this authenticated courier. No credentials, logo digest, customer or
-- other courier data. Assignment, grouping, GPS, PIN and collection rules
-- remain in the existing shared store-level pipeline.
create function public.pitacco_driver_marketplace_brands_v2()
returns table(delivery_id uuid,provider text,brand_name text)
language plpgsql stable security definer set search_path='' as $courier_brands$
begin
 if auth.uid() is null or not public.pitacco_courier_session_ready() then
  return;
 end if;
 return query
 select d.id,x.provider,r.name
 from public.deliveries d
 join public.couriers c on c.id=d.courier_id and c.user_id=auth.uid() and c.active and c.store_id=d.store_id
 join pitacco_private.marketplace_order_identity_v2 x on x.order_id=d.order_id and x.store_id=d.store_id
  and x.provider=d.source::text and x.environment='production'
 join pitacco_private.marketplace_brand_revisions_v2 r on r.revision=x.brand_revision and r.connection_id=x.connection_id
 where d.status not in ('entregue','cancelada') and d.logistics_provider='loja';
end $courier_brands$;
revoke all on function public.pitacco_driver_marketplace_brands_v2() from public,anon,authenticated,service_role;

-- Trusted host lookup, not a client API or activation switch. Resolve from
-- the immutable admitted order, never from caller-supplied marketplace IDs.
-- The legacy pilot continues using its original functions until cutover.
create function pitacco_private.marketplace_99food_resolve_order_v2(p_order uuid,p_store uuid)
returns jsonb language sql stable security invoker set search_path='' as $scope_order$
 select jsonb_build_object('store_id',x.store_id,'connection_id',x.connection_id,
  'app_id',s.app_id,'app_shop_id',s.app_shop_id,'shop_id',c.external_shop_id)
 from pitacco_private.marketplace_order_identity_v2 x
 join public.orders o on o.id=x.order_id and o.store_id=x.store_id and o.source='99food'
 join pitacco_private.food99_production_admissions a on a.order_id=o.id and a.store_id=o.store_id
  and a.request_id=o.request_id and a.provider_order_id=x.external_order_id
 join pitacco_private.marketplace_connections_v2 c on c.id=x.connection_id and c.store_id=x.store_id
  and c.provider=x.provider and c.environment=x.environment
 join pitacco_private.marketplace_99food_scope_v2 s on s.connection_id=c.id and s.store_id=c.store_id
 join pitacco_private.marketplace_intake_rollout_v2 r on r.store_id=c.store_id and r.provider=c.provider
 where x.order_id=p_order and x.store_id=p_store and x.provider='99food' and x.environment='production'
  and r.enabled and s.enabled and c.state='authorized'
  and o.receipt->>'marketplace_connection_id'=c.id::text
  and o.receipt->>'external_order_id'=x.external_order_id
  and o.receipt->>'provider_app_id'=s.app_id
  and o.receipt->>'provider_app_shop_id'=s.app_shop_id
  and o.receipt->>'provider_shop_id'=c.external_shop_id
  and o.receipt->>'environment'='production'
  and o.receipt->'is_test'='false'::jsonb and o.receipt->'test'='false'::jsonb
  and o.receipt->'provider_sandbox'='false'::jsonb;
$scope_order$;
revoke all on function pitacco_private.marketplace_99food_resolve_order_v2(uuid,uuid) from public,anon,authenticated,service_role;

-- Host lookup after authenticated courier session verification. It does not
-- authorize a POST; existing custody/PIN/reservation/commercial gates remain
-- mandatory in the eventual scoped database mutation implementation.
create function pitacco_private.marketplace_99food_resolve_delivery_v2(p_delivery uuid,p_actor uuid)
returns jsonb language sql stable security invoker set search_path='' as $scope_delivery$
 select pitacco_private.marketplace_99food_resolve_order_v2(d.order_id,d.store_id)
 from public.deliveries d
 join public.couriers c on c.id=d.courier_id and c.store_id=d.store_id
 join auth.users u on u.id=c.user_id
 where d.id=p_delivery and c.user_id=p_actor and c.active and c.fleet_type='propria'
  and (u.banned_until is null or u.banned_until<=now())
  and d.source='99food' and d.logistics_provider='loja';
$scope_delivery$;
revoke all on function pitacco_private.marketplace_99food_resolve_delivery_v2(uuid,uuid) from public,anon,authenticated,service_role;

-- Rehearsal of the actual scoped admission transaction. Every new runtime
-- binding is disabled; no host service is switched to this API by this file.
-- Keep the legacy store/order uniqueness until every downstream SQL lookup
-- is audited. Conflicting provider order IDs are rejected, not merged.
create table pitacco_private.marketplace_99food_runtime_v2 (
 connection_id uuid primary key references pitacco_private.marketplace_99food_scope_v2(connection_id),
 admission_enabled boolean not null default false,
 native_enabled boolean not null default false,
 cutover_at timestamptz not null default clock_timestamp()
);
alter table pitacco_private.marketplace_99food_runtime_v2 enable row level security;
revoke all on pitacco_private.marketplace_99food_runtime_v2 from public,anon,authenticated,service_role;

-- The money formula is unchanged. Historical scoped receipts use the exact
-- registered tuple even if an account is later paused. The admission gate
-- independently verifies active authorization and the store's plan.

-- Source: schema_candidate.sql lines 1014-1241
create function pitacco_private.marketplace_99food_admit_v2(
 p_connection uuid,p_store uuid,p_request uuid,p_event_digest text,p_event_time bigint,p_receipt jsonb
) returns jsonb language plpgsql security invoker set search_path='' as $admit$
declare
 oid text; existing public.orders%rowtype; prev pitacco_private.food99_production_admissions%rowtype;
 total numeric; subtotal numeric; freight numeric; service numeric; collect numeric;
 pay jsonb; new_order uuid; cutoff timestamptz; native boolean; basis bigint;
 scope_app text; scope_app_shop text; scope_shop text; native_enabled boolean; projection jsonb;
 paid_own boolean; verified_own boolean; recovered boolean; product_discount numeric;
begin

 select s.app_id,s.app_shop_id,c.external_shop_id,rt.cutover_at,rt.native_enabled
 into scope_app,scope_app_shop,scope_shop,cutoff,native_enabled
 from pitacco_private.marketplace_connections_v2 c
 join pitacco_private.marketplace_99food_scope_v2 s on s.connection_id=c.id and s.store_id=c.store_id
 join pitacco_private.marketplace_99food_runtime_v2 rt on rt.connection_id=c.id
 join pitacco_private.marketplace_intake_rollout_v2 ro on ro.store_id=c.store_id and ro.provider=c.provider
 where c.id=p_connection and c.store_id=p_store and c.provider='99food' and c.environment='production'
  and c.state='authorized' and s.enabled and ro.enabled and rt.admission_enabled
 for update of c for share of s,rt,ro;
 if not found then raise exception '99FOOD_SCOPED_ADMISSION_DISABLED';end if;
 -- Reject caller-chosen brand snapshots; the private binding creates them.
 if p_receipt?'marketplace_identity' or p_receipt?'marketplace_connection_id' then
  raise exception '99FOOD_SCOPED_IDENTITY_INPUT';
 end if;
 -- Existing unreconciled-finance records are protected by a separate
 -- deployed ledger. Do not permit caller assertions or invented values.
 if p_receipt->>'provider_finance_state'='unreconciled'
 or p_receipt->'provider_operational_payment_verified'='true'::jsonb
 or p_receipt->'provider_operational_verified'='true'::jsonb then
  raise exception '99FOOD_SCOPED_UNRECONCILED_NOT_ENABLED';
 end if;
 paid_own:=coalesce(p_receipt->'provider_paid_own_verified'='true'::jsonb and p_receipt->>'logistics'='loja',false);
 verified_own:=paid_own or coalesce(p_receipt->'provider_verified_own'='true'::jsonb and p_receipt->>'logistics'='loja',false);
 recovered:=(verified_own or coalesce(p_receipt->'provider_verified_platform'='true'::jsonb and p_receipt->>'logistics'='marketplace',false)) and coalesce(p_receipt->'provider_status'='200'::jsonb,false);
 if p_request is null or coalesce(p_event_digest,'') !~ '^[a-f0-9]{64}$'
 or p_event_time is null or p_event_time<extract(epoch from cutoff)
 or p_event_time<extract(epoch from clock_timestamp())-(case when recovered then 86400 else 250 end)
 or (recovered and (coalesce(p_receipt->>'provider_recovery_observed_epoch','')!~'^[0-9]{10}$' or
  (p_receipt->>'provider_recovery_observed_epoch')::numeric not between extract(epoch from clock_timestamp())-30 and extract(epoch from clock_timestamp())+5))
 or p_event_time>extract(epoch from clock_timestamp())+30 then
  raise exception '99FOOD_PRODUCTION_EVENT';
 end if;
 if jsonb_typeof(p_receipt) is distinct from 'object'
 or p_receipt->>'source' is distinct from '99food'
 or p_receipt->>'environment' is distinct from 'production'
 or p_receipt->'is_test' is distinct from 'false'::jsonb
 or p_receipt->'test' is distinct from 'false'::jsonb
 or p_receipt->'provider_sandbox' is distinct from 'false'::jsonb

 or p_receipt->>'provider_app_id' is distinct from scope_app
 or p_receipt->>'provider_shop_id' is distinct from scope_shop
 or p_receipt->>'provider_app_shop_id' is distinct from scope_app_shop
 or coalesce(p_receipt->>'logistics','') not in ('loja','marketplace')
 or (p_receipt->'provider_status' is distinct from '100'::jsonb and not recovered)
 or p_receipt->'provider_payment_review' is distinct from 'false'::jsonb
 or p_receipt->'provider_settlement_unverified' is distinct from 'true'::jsonb
 or coalesce(p_receipt->>'external_order_id','') !~ '^[1-9][0-9]{0,18}$'
 or coalesce(p_receipt->>'display_number','') !~ '^[1-9][0-9]{0,11}$'
 or p_receipt->>'external_order_number' is distinct from p_receipt->>'display_number'
 or jsonb_typeof(p_receipt->'items') is distinct from 'array'
 then raise exception '99FOOD_PRODUCTION_RECEIPT';end if;
 if jsonb_array_length(p_receipt->'items')<1 then raise exception '99FOOD_PRODUCTION_ITEMS';end if;
 oid:=p_receipt->>'external_order_id';
 if oid::numeric>9223372036854775807 then raise exception '99FOOD_PRODUCTION_ID';end if;
 p_receipt:=p_receipt||jsonb_build_object('marketplace_connection_id',p_connection);
 native:=p_receipt->>'logistics'='marketplace';
 if native then
  if native_enabled is not true then
   raise exception '99FOOD_NATIVE_ADMISSION_DISABLED';end if;
  basis:=pitacco_private.food99_native_financial_basis(p_receipt);
  if basis is null or pitacco_private.commission_product_base_by_source('99food',p_receipt) is distinct from basis then
   raise exception '99FOOD_PRODUCTION_FINANCIAL';end if;
  total:=basis::numeric/100;
  if not coalesce((((p_receipt->>'payment' in ('PIX','ONLINE')
   and p_receipt->>'payment_status'='paid' and p_receipt->'payment_online'='true'::jsonb)
   or (p_receipt->'provider_verified_platform'='true'::jsonb
   and p_receipt->'provider_platform_payment_on_delivery'='true'::jsonb
   and p_receipt->>'provider_pay_channel' in ('153','154','262','263','264')
   and p_receipt->>'payment'=case when p_receipt->>'provider_pay_channel'='153' then 'CASH' else 'card_on_delivery' end
   and p_receipt->>'payment_status'='pending' and p_receipt->'payment_online'='false'::jsonb
   and coalesce(p_receipt->>'provider_platform_store_collection','') ~ '^[0-9]{1,10}([.][0-9]{1,2})?$'))
   and p_receipt->'collect_on_delivery'='false'::jsonb and p_receipt->'payment_on_delivery'='false'::jsonb
   and p_receipt->'amount_to_collect'='0'::jsonb
   and p_receipt->'provider_customer_total_unknown'=to_jsonb(p_receipt->>'provider_customer_total' is null)
   and p_receipt->'total' is not distinct from p_receipt->'provider_customer_total'
   and (p_receipt->>'provider_customer_total' is null or p_receipt->>'provider_customer_total' ~ '^[0-9]{1,10}([.][0-9]{1,2})?$')
   and not (p_receipt?'provider_dispatch')),false) then raise exception '99FOOD_PRODUCTION_PAYMENT';end if;
 else
 if (not verified_own and p_receipt->'discount' is distinct from '0'::jsonb) or nullif(btrim(p_receipt->>'address'),'') is null then
  raise exception '99FOOD_PRODUCTION_RECEIPT';end if;
 if coalesce(p_receipt->>'total','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 or coalesce(p_receipt->>'subtotal','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 or coalesce(p_receipt->>'delivery_fee_customer','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 or coalesce(p_receipt->>'provider_service_fee','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 or coalesce(p_receipt->>'amount_to_collect','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 then raise exception '99FOOD_PRODUCTION_AMOUNTS';end if;
 total:=(p_receipt->>'total')::numeric;
 subtotal:=(p_receipt->>'subtotal')::numeric;
 freight:=(p_receipt->>'delivery_fee_customer')::numeric;
 service:=(p_receipt->>'provider_service_fee')::numeric;
 collect:=(p_receipt->>'amount_to_collect')::numeric;
 pay:=pitacco_private.courier_payment_details(p_receipt,total);

 product_discount:=0;
 if verified_own then
  if coalesce(p_receipt->>'discount','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$' then
   raise exception '99FOOD_OWN_DISCOUNT_REVIEW';end if;
  product_discount:=(p_receipt->>'discount')::numeric;
  if not paid_own and not coalesce((
   p_receipt->>'provider_pay_channel' in ('153','154','262','263','264')
   and p_receipt->>'payment'=case when p_receipt->>'provider_pay_channel'='153' then 'CASH' else 'card_on_delivery' end
   and p_receipt->'payment_online'='false'::jsonb
   and p_receipt->>'payment_status'='pending'
   and coalesce(p_receipt->>'provider_original_payment_time','0')='0'
  ),false) then raise exception '99FOOD_OFFLINE_OWN_REVIEW';end if;
 end if;
 if paid_own then
  if coalesce(p_receipt->>'provider_original_payment_time','') !~ '^[0-9]{10}$'
   or coalesce(p_receipt->>'provider_pay_channel','') !~ '^[1-9][0-9]{0,11}$'
   or p_receipt->>'payment' not in ('PIX','ONLINE')
   or p_receipt->'payment_online' is distinct from 'true'::jsonb
   or p_receipt->>'payment_status' is distinct from 'paid'
   or p_receipt->'collect_on_delivery' is distinct from 'false'::jsonb
   or p_receipt->'payment_on_delivery' is distinct from 'false'::jsonb
   or collect<>0 then raise exception '99FOOD_PAID_OWN_REVIEW';end if;
 end if;
 if subtotal<=0 or product_discount<0 or product_discount>=subtotal or total<>subtotal-product_discount+freight+service
 or pitacco_private.commission_product_base_by_source('99food',p_receipt) is distinct from ((subtotal-product_discount)*100)::bigint
 then raise exception '99FOOD_PRODUCTION_FINANCIAL';end if;
 if not coalesce((
  (p_receipt->>'payment' in ('CASH','card_on_delivery') and p_receipt->>'payment_status'='pending'
   and p_receipt->'collect_on_delivery'='true'::jsonb and p_receipt->'payment_on_delivery'='true'::jsonb
   and collect=total and pay->>'state'='collect' and (pay->>'amount')::numeric=collect)
  or (p_receipt->>'payment' in ('PIX','ONLINE') and p_receipt->>'payment_status'='paid'
   and p_receipt->'collect_on_delivery'='false'::jsonb and p_receipt->'payment_on_delivery'='false'::jsonb
   and collect=0 and pay->>'state'='paid')
 ),false) then raise exception '99FOOD_PRODUCTION_PAYMENT';end if;
 end if;
 if pitacco_private.control_store_order_gate(p_store)->>'orders_blocked' is distinct from 'false'
 or pitacco_private.control_store_order_gate(p_store)->>'plan_access' is distinct from 'ready'
 then raise exception '99FOOD_PRODUCTION_COMMERCIAL_GATE';end if;
 perform pg_advisory_xact_lock(hashtextextended('99food-production:'||p_store::text||':'||oid,0));
 select * into prev from pitacco_private.food99_production_admissions where store_id=p_store and provider_order_id=oid;
 if found then

  if prev.request_id is distinct from p_request or not exists(
   select 1 from pitacco_private.marketplace_order_identity_v2 x
   where x.order_id=prev.order_id and x.store_id=p_store and x.connection_id=p_connection and x.external_order_id=oid
  ) then raise exception '99FOOD_PRODUCTION_REQUEST_CONFLICT';end if;
  return jsonb_build_object('status','duplicate','order_id',prev.order_id);
 end if;
 if exists(select 1 from public.orders where store_id=p_store and
  (request_id=p_request or (source='99food' and receipt->>'external_order_id'=oid)))
 then raise exception '99FOOD_PRODUCTION_EXISTING_ORDER_REVIEW';end if;
 insert into public.orders(store_id,channel,source,status,preparation_status,gross,request_id,receipt)
 values(p_store,'99Food','99food','pending','preparing',total,p_request,p_receipt)
 returning id into new_order;
 select * into existing from public.orders where id=new_order;
 if existing.status is distinct from 'pending' or existing.preparation_status is distinct from 'preparing'
 or existing.gross is distinct from total or existing.receipt->>'external_order_id' is distinct from oid
 or exists(select 1 from public.deliveries where order_id=new_order)
 or exists(select 1 from public.print_jobs where order_id=new_order)
 then raise exception '99FOOD_PRODUCTION_UNEXPECTED_SIDE_EFFECT';end if;
 insert into pitacco_private.food99_production_admissions(store_id,provider_order_id,request_id,order_id,event_digest)
 values(p_store,oid,p_request,new_order,p_event_digest);

 if not pitacco_private.marketplace_99food_project_new_order_v2(new_order,p_store,scope_app,scope_app_shop,
  scope_shop,oid,p_request,p_event_digest) then raise exception '99Food new order projection unavailable';end if;
 if recovered then
  update public.orders set status='accepted',accepted_at=clock_timestamp(),
   receipt=receipt||jsonb_build_object('provider_accept_confirmed_at',clock_timestamp(),'provider_recovered_accepted',true)
  where id=new_order;
  insert into public.operation_audit(store_id,order_id,action,details)
  values(p_store,new_order,'99food_production_recovered_accepted',jsonb_build_object('provider_status',200,'official_observed_epoch',p_receipt->'provider_recovery_observed_epoch'));
  if not exists(select 1 from public.orders where id=new_order and status='accepted' and preparation_status='preparing') then
   raise exception '99FOOD_RECOVERY_STATE';end if;
 end if;
 return jsonb_build_object('status','admitted','order_id',new_order);
end $admit$;
revoke all on function pitacco_private.marketplace_99food_admit_v2(uuid,uuid,uuid,text,bigint,jsonb) from public,anon,authenticated,service_role;

create function pitacco_private.marketplace_99food_admission_ready_v2(p_connection uuid,p_store uuid)
returns boolean language sql stable security invoker set search_path='' as $ready_admit$
 select exists(
  select 1 from pitacco_private.marketplace_connections_v2 c
  join pitacco_private.marketplace_99food_scope_v2 s on s.connection_id=c.id and s.store_id=c.store_id
  join pitacco_private.marketplace_99food_runtime_v2 rt on rt.connection_id=c.id
  join pitacco_private.marketplace_intake_rollout_v2 ro on ro.store_id=c.store_id and ro.provider=c.provider
  where c.id=p_connection and c.store_id=p_store and c.provider='99food' and c.environment='production'
   and c.state='authorized' and s.enabled and ro.enabled and rt.admission_enabled
 );
$ready_admit$;
revoke all on function pitacco_private.marketplace_99food_admission_ready_v2(uuid,uuid) from public,anon,authenticated,service_role;

-- Separate operational switches per account, default OFF. Existing pilot
-- flags still apply to unscoped historical orders only.
alter table pitacco_private.marketplace_99food_runtime_v2
 add column actions_enabled boolean not null default false,
 add column print_enabled boolean not null default false,
 add column delivery_enabled boolean not null default false,
 add column partner_enabled boolean not null default false,
 add column own_logistics_enabled boolean not null default false;

create function pitacco_private.marketplace_99food_action_gate_v2(p_order uuid)
returns table(cutover_at timestamptz,print_enabled boolean,delivery_enabled boolean)
language sql stable security invoker set search_path='' as $action_gate$
 select rt.cutover_at,rt.print_enabled,rt.delivery_enabled
 from public.orders o
 join pitacco_private.marketplace_order_identity_v2 x on x.order_id=o.id and x.store_id=o.store_id
 join pitacco_private.marketplace_99food_runtime_v2 rt on rt.connection_id=x.connection_id
 where o.id=p_order and rt.admission_enabled and rt.actions_enabled
 and pitacco_private.marketplace_99food_resolve_order_v2(o.id,o.store_id)->>'connection_id'=x.connection_id::text
 union all
 select p.cutover_at,p.print_enabled,p.delivery_enabled
 from public.orders o
 join pitacco_private.food99_production_pilot p on p.store_id=o.store_id and p.enabled and p.actions_enabled
 where o.id=p_order and o.source='99food' and o.receipt->>'environment'='production'
 and o.receipt->>'provider_app_id'='5764607618813790295'
 and o.receipt->>'provider_shop_id'='5764608224175853542'
 and o.receipt->>'provider_app_shop_id'='8732707e-e0e4-47af-b930-3e7d2d9042b9'
 and not (o.receipt?'marketplace_connection_id')
 and not exists(select 1 from pitacco_private.marketplace_order_identity_v2 x where x.order_id=o.id);
$action_gate$;
revoke all on function pitacco_private.marketplace_99food_action_gate_v2(uuid) from public,anon,authenticated,service_role;

-- Automatic acceptance remains one shared store preference; eligibility
-- still requires the separate gate for the particular order.

-- Source: schema_candidate.sql lines 1459-1875
create function pitacco_private.marketplace_99food_action_bound_v2(p_id uuid,p_connection uuid,p_store uuid)
returns boolean language sql stable security invoker set search_path='' as $action_bound$
 select exists(select 1 from pitacco_private.food99_production_actions q
 join public.orders o on o.id=q.order_id and o.store_id=q.store_id and o.source='99food'
 join pitacco_private.marketplace_order_identity_v2 x on x.order_id=o.id and x.store_id=o.store_id
 join pitacco_private.food99_production_admissions a on a.order_id=o.id and a.store_id=o.store_id
  and a.request_id=o.request_id and a.provider_order_id=x.external_order_id
 where q.id=p_id and q.store_id=p_store and x.connection_id=p_connection
  and x.provider='99food' and x.environment='production'
  and o.receipt->>'marketplace_connection_id'=p_connection::text
  and o.receipt->>'external_order_id'=x.external_order_id);
$action_bound$;
revoke all on function pitacco_private.marketplace_99food_action_bound_v2(uuid,uuid,uuid) from public,anon,authenticated,service_role;

create function pitacco_private.marketplace_99food_enqueue_auto_v2(p_connection uuid,p_store uuid)
returns jsonb language plpgsql security invoker set search_path='' as $scoped_auto$
declare o uuid;
begin
 if not pitacco_private.food99_production_auto_policy(p_store)
 or not pitacco_private.marketplace_99food_admission_ready_v2(p_connection,p_store)
 or pitacco_private.control_store_order_gate(p_store)->>'orders_blocked' is distinct from 'false'
 or pitacco_private.control_store_order_gate(p_store)->>'plan_access' is distinct from 'ready' then return null;end if;
 select p.id into o from public.orders p
 join pitacco_private.marketplace_order_identity_v2 x on x.order_id=p.id and x.store_id=p.store_id
 join pitacco_private.food99_production_admissions a on a.order_id=p.id and a.store_id=p.store_id and a.request_id=p.request_id
 cross join lateral pitacco_private.marketplace_99food_action_gate_v2(p.id) g
 where p.store_id=p_store and x.connection_id=p_connection and p.source='99food' and p.status='pending'
 and p.preparation_status='preparing' and p.receipt->'provider_status'='100'::jsonb
 and p.created_at>=g.cutover_at and p.created_at>=clock_timestamp()-interval '120 seconds'
 and a.created_at>=clock_timestamp()-interval '120 seconds' and p.scheduled_for is null
 and not exists(select 1 from pitacco_private.food99_production_actions q where q.order_id=p.id)
 order by p.created_at,p.id limit 1 for update of p skip locked;
 if not found then return null;end if;
 return pitacco_private.food99_production_enqueue(o,null,'confirm');
end $scoped_auto$;
revoke all on function pitacco_private.marketplace_99food_enqueue_auto_v2(uuid,uuid) from public,anon,authenticated,service_role;

create function pitacco_private.marketplace_99food_action_can_send_v2(p_id uuid,p_connection uuid,p_store uuid,p_reserved boolean)
returns boolean language sql stable security invoker set search_path='' as $scoped_send$
 select pitacco_private.marketplace_99food_action_bound_v2(p_id,p_connection,p_store)
  and pitacco_private.food99_production_can_send(p_id,p_reserved);
$scoped_send$;
revoke all on function pitacco_private.marketplace_99food_action_can_send_v2(uuid,uuid,uuid,boolean) from public,anon,authenticated,service_role;
create function pitacco_private.marketplace_99food_action_reserve_v2(p_id uuid,p_connection uuid,p_store uuid)
returns boolean language plpgsql security invoker set search_path='' as $scoped_reserve$
begin
 if not pitacco_private.marketplace_99food_action_can_send_v2(p_id,p_connection,p_store,false) then return false;end if;
 return pitacco_private.food99_production_reserve(p_id);
end $scoped_reserve$;
revoke all on function pitacco_private.marketplace_99food_action_reserve_v2(uuid,uuid,uuid) from public,anon,authenticated,service_role;
-- Durable evidence from an already issued operation may be recorded even
-- if a manager pauses the connection after the POST. No second POST.
create function pitacco_private.marketplace_99food_action_record_v2(p_id uuid,p_connection uuid,p_store uuid,p_state text,p_errno integer)
returns boolean language plpgsql security invoker set search_path='' as $scoped_record$
begin
 if not pitacco_private.marketplace_99food_action_bound_v2(p_id,p_connection,p_store) then return false;end if;
 return pitacco_private.food99_production_record(p_id,p_state,p_errno);
end $scoped_record$;
revoke all on function pitacco_private.marketplace_99food_action_record_v2(uuid,uuid,uuid,text,integer) from public,anon,authenticated,service_role;
create function pitacco_private.marketplace_99food_action_commit_v2(p_id uuid,p_connection uuid,p_store uuid,p_status integer)
returns boolean language plpgsql security invoker set search_path='' as $scoped_commit$
begin
 if not pitacco_private.marketplace_99food_action_bound_v2(p_id,p_connection,p_store) then return false;end if;
 return pitacco_private.food99_production_commit_preparation(p_id,p_status);
end $scoped_commit$;
revoke all on function pitacco_private.marketplace_99food_action_commit_v2(uuid,uuid,uuid,integer) from public,anon,authenticated,service_role;


create function pitacco_private.marketplace_99food_reconcile_cancel_v2(
 p_connection uuid,p_store uuid,p_external text,p_request uuid,p_status integer,p_observed bigint
) returns jsonb language plpgsql security invoker set search_path='' as $cancel$
declare o public.orders%rowtype; s uuid:=p_store; collected_ids uuid[];
begin
 if p_external is null or p_external!~'^[1-9][0-9]{0,18}$'
 or p_request is null or p_status is null or p_status not in (901,902,903,921,922,923,941,942,943,944,945,946,961,971,981)
 or p_observed is null or p_observed not between extract(epoch from clock_timestamp())-30 and extract(epoch from clock_timestamp())+5
 or not pitacco_private.marketplace_99food_admission_ready_v2(p_connection,s)
 then return jsonb_build_object('status','review');end if;
 select p.* into o from public.orders p join pitacco_private.food99_production_admissions a
 on a.order_id=p.id and a.store_id=p.store_id and a.request_id=p.request_id
 where a.store_id=s and a.provider_order_id=p_external and a.request_id=p_request
 and p.source='99food' and p.receipt->>'external_order_id'=p_external
 and p.receipt->>'environment'='production' and p.receipt->'provider_sandbox'='false'::jsonb
 and p.receipt->'is_test'='false'::jsonb and p.receipt->'test'='false'::jsonb
 and pitacco_private.marketplace_99food_resolve_order_v2(p.id,p.store_id)->>'connection_id'=p_connection::text for update of p;
 if not found then return jsonb_build_object('status','not_admitted');end if;
 if o.status='cancelled' and o.receipt->'provider_status'=to_jsonb(p_status)
 and o.receipt ? 'provider_cancel_confirmed_at' then return jsonb_build_object('status','duplicate');end if;
 if o.status not in ('pending','accepted') or o.preparation_status='completed'
 or o.receipt->'provider_status' not in ('100'::jsonb,'200'::jsonb,'400'::jsonb,'500'::jsonb)
 or not (o.receipt->>'logistics'='loja' or (o.receipt->>'logistics'='marketplace' and pitacco_private.food99_native_financial_basis(o.receipt) is not null))
 or exists(select 1 from pitacco_private.food99_production_actions j where j.order_id=o.id
 and j.state in ('reserved','acknowledged') and j.action<>'cancel'
 and greatest(j.created_at,coalesce(j.acknowledged_at,j.created_at))>clock_timestamp()-interval '2 minutes')
 then return jsonb_build_object('status','review');end if;
 perform 1 from public.deliveries d where d.order_id=o.id order by d.id for update;
 -- Native marketplace cancellation never changes a Pitacco courier's custody.
 if o.receipt->>'logistics'='marketplace' and exists(select 1 from public.deliveries d where d.order_id=o.id) then
  return jsonb_build_object('status','review');end if;
 if exists(select 1 from public.deliveries d where d.order_id=o.id and
 (d.store_id is distinct from o.store_id or d.source is distinct from '99food' or d.logistics_provider is distinct from 'loja'
 or d.status='entregue' or d.delivery_code_verified_at is not null
 or (d.collected_at is not null and not exists(select 1 from public.couriers c where c.id=d.courier_id and c.store_id=d.store_id and c.fleet_type='propria'))))
 then return jsonb_build_object('status','review');end if;
 select coalesce(array_agg(d.id),'{}'::uuid[]) into collected_ids from public.deliveries d
 where d.order_id=o.id and d.collected_at is not null;
 update public.orders set status='cancelled',
 receipt=receipt||jsonb_build_object('provider_status',p_status,'provider_cancel_confirmed_at',clock_timestamp(),'provider_refund_review_required',true)
 where id=o.id;
 update public.deliveries set status='cancelada',updated_at=clock_timestamp()
 where order_id=o.id and store_id=s and status not in ('entregue','cancelada');
 -- Only collected deliveries depend on the separately installed return workflow.
 if cardinality(collected_ids)>0 then
  if to_regclass('pitacco_private.own_delivery_returns') is null then
   raise exception '99FOOD_PRODUCTION_RETURN_WORKFLOW_MISSING';end if;
  if exists(select 1 from unnest(collected_ids) x(id) where not exists(
   select 1 from pitacco_private.own_delivery_returns q where q.delivery_id=x.id and q.order_id=o.id
   and q.store_id=s and q.reason='customer_cancelled' and q.state in ('returning','at_store','received')))
  then raise exception '99FOOD_PRODUCTION_RETURN_NOT_PRESERVED';end if;
 end if;
 update pitacco_private.food99_production_actions set state='review',provider_status=p_status
 where order_id=o.id and store_id=s and state<>'committed' and action<>'cancel';
 update pitacco_private.food99_production_actions set state='committed',provider_status=p_status,committed_at=clock_timestamp()
 where order_id=o.id and store_id=s and action='cancel' and state='acknowledged' and provider_errno=0;
 insert into public.operation_audit(store_id,order_id,action,details)
 values(s,o.id,'99food_production_cancel_confirmed',jsonb_build_object('provider_status',p_status,'official_observed_epoch',p_observed,'refund_review_required',true));
 return jsonb_build_object('status','cancelled');
end $cancel$;


revoke all on function pitacco_private.marketplace_99food_reconcile_cancel_v2(uuid,uuid,text,uuid,integer,bigint) from public,anon,authenticated,service_role;


-- Host read-only action selection. Explicit connection and store are bound in
-- every private operation, not inferred from the public order number.
create function pitacco_private.marketplace_99food_next_action_v2(p_connection uuid,p_store uuid)
returns jsonb language sql stable security invoker set search_path='' as $next_scoped_action$
 select jsonb_build_object('id',q.id,'action',q.action,'automatic',q.actor_id is null,
  'reason_id',q.reason_id,'reason',q.reason,
  'local',jsonb_build_object('id',o.id,'store_id',o.store_id,'source',o.source,'request_id',o.request_id,
  'status',o.status,'preparation_status',o.preparation_status,'receipt',
  jsonb_build_object('external_order_id',o.receipt->'external_order_id','environment',o.receipt->'environment',
   'provider_app_id',o.receipt->'provider_app_id','provider_shop_id',o.receipt->'provider_shop_id',
   'provider_app_shop_id',o.receipt->'provider_app_shop_id','is_test',o.receipt->'is_test','test',o.receipt->'test',
   'provider_sandbox',o.receipt->'provider_sandbox','logistics',o.receipt->'logistics',
   'provider_status',o.receipt->'provider_status','marketplace_connection_id',o.receipt->'marketplace_connection_id')))
 from pitacco_private.food99_production_actions q
 join public.orders o on o.id=q.order_id and o.store_id=q.store_id
 join pitacco_private.marketplace_order_identity_v2 x on x.order_id=o.id and x.store_id=o.store_id
 where q.store_id=p_store and x.connection_id=p_connection and q.state='queued'
  and pitacco_private.marketplace_99food_action_can_send_v2(q.id,p_connection,p_store,false)
 order by case when q.action='confirm' then 0 else 1 end,q.created_at,q.id limit 1;
$next_scoped_action$;
revoke all on function pitacco_private.marketplace_99food_next_action_v2(uuid,uuid) from public,anon,authenticated,service_role;
create function pitacco_private.marketplace_99food_action_preflight_v2(p_connection uuid,p_store uuid)
returns jsonb language sql stable security invoker set search_path='' as $preflight_action$
 select jsonb_build_object('enabled',pitacco_private.marketplace_99food_admission_ready_v2(p_connection,p_store)
  and exists(select 1 from pitacco_private.marketplace_99food_runtime_v2 rt where rt.connection_id=p_connection and rt.actions_enabled),
  'orders_blocked',pitacco_private.control_store_order_gate(p_store)->>'orders_blocked',
  'plan_access',pitacco_private.control_store_order_gate(p_store)->>'plan_access');
$preflight_action$;
revoke all on function pitacco_private.marketplace_99food_action_preflight_v2(uuid,uuid) from public,anon,authenticated,service_role;

-- Historical identity proof is independent of enabled status. A disabled
-- connection cannot send new operations, but a durable positive ACK must
-- still be recoverable without redirecting to a different marketplace.
create function pitacco_private.marketplace_99food_persisted_scope_v2(p_order uuid,p_store uuid)
returns boolean language sql stable security invoker set search_path='' as $persisted_scope$
 select exists(
 select 1 from public.orders o
 join pitacco_private.food99_production_admissions a on a.order_id=o.id and a.store_id=o.store_id
   and a.request_id=o.request_id and a.provider_order_id=o.receipt->>'external_order_id'
 left join pitacco_private.marketplace_order_identity_v2 x on x.order_id=o.id and x.store_id=o.store_id
 left join pitacco_private.marketplace_connections_v2 c on c.id=x.connection_id and c.store_id=x.store_id
  and c.provider=x.provider and c.environment=x.environment
 left join pitacco_private.marketplace_99food_scope_v2 s on s.connection_id=c.id and s.store_id=c.store_id
 where o.id=p_order and o.store_id=p_store and o.source='99food'
 and o.receipt->>'environment'='production' and o.receipt->'is_test'='false'::jsonb
 and o.receipt->'test'='false'::jsonb and o.receipt->'provider_sandbox'='false'::jsonb
 and ((x.order_id is null and not (o.receipt?'marketplace_connection_id')
   and o.store_id='8732707e-e0e4-47af-b930-3e7d2d9042b9'::uuid
   and o.receipt->>'provider_app_id'='5764607618813790295'
   and o.receipt->>'provider_shop_id'='5764608224175853542'
   and o.receipt->>'provider_app_shop_id'='8732707e-e0e4-47af-b930-3e7d2d9042b9')
  or (x.provider='99food' and x.environment='production'
   and x.external_order_id=a.provider_order_id and x.connection_id::text=o.receipt->>'marketplace_connection_id'
   and s.app_id=o.receipt->>'provider_app_id' and s.app_shop_id=o.receipt->>'provider_app_shop_id'
   and c.external_shop_id=o.receipt->>'provider_shop_id')));
$persisted_scope$;
revoke all on function pitacco_private.marketplace_99food_persisted_scope_v2(uuid,uuid) from public,anon,authenticated,service_role;

create function pitacco_private.marketplace_99food_partner_gate_v2(p_order uuid)
returns table(cutover_at timestamptz)
language sql stable security invoker set search_path='' as $partner_gate$
 select rt.cutover_at from public.orders o
 join pitacco_private.marketplace_order_identity_v2 x on x.order_id=o.id and x.store_id=o.store_id
 join pitacco_private.marketplace_99food_runtime_v2 rt on rt.connection_id=x.connection_id
 where o.id=p_order and rt.partner_enabled and rt.native_enabled and rt.admission_enabled
  and pitacco_private.marketplace_99food_resolve_order_v2(o.id,o.store_id)->>'connection_id'=x.connection_id::text
 union all
 select p.cutover_at from public.orders o join pitacco_private.food99_production_pilot p on p.store_id=o.store_id and p.enabled and p.partner_status_enabled
 where o.id=p_order and not (o.receipt?'marketplace_connection_id')
  and not exists(select 1 from pitacco_private.marketplace_order_identity_v2 x where x.order_id=o.id)
  and pitacco_private.marketplace_99food_persisted_scope_v2(o.id,o.store_id);
$partner_gate$;
revoke all on function pitacco_private.marketplace_99food_partner_gate_v2(uuid) from public,anon,authenticated,service_role;
create function pitacco_private.marketplace_99food_own_gate_v2(p_order uuid)
returns table(cutover_at timestamptz)
language sql stable security invoker set search_path='' as $own_gate$
 select rt.cutover_at from public.orders o
 join pitacco_private.marketplace_order_identity_v2 x on x.order_id=o.id and x.store_id=o.store_id
 join pitacco_private.marketplace_99food_runtime_v2 rt on rt.connection_id=x.connection_id
 cross join lateral pitacco_private.marketplace_99food_action_gate_v2(o.id) a
 where o.id=p_order and rt.own_logistics_enabled and a.delivery_enabled
 union all
 select p.cutover_at from public.orders o
 join pitacco_private.food99_production_pilot p on p.store_id=o.store_id and p.enabled and p.actions_enabled and p.delivery_enabled and p.own_logistics_enabled
 where o.id=p_order and not (o.receipt?'marketplace_connection_id')
  and not exists(select 1 from pitacco_private.marketplace_order_identity_v2 x where x.order_id=o.id)
  and pitacco_private.marketplace_99food_persisted_scope_v2(o.id,o.store_id);
$own_gate$;
revoke all on function pitacco_private.marketplace_99food_own_gate_v2(uuid) from public,anon,authenticated,service_role;

create function pitacco_private.marketplace_99food_partner_enabled_v2(p_connection uuid,p_store uuid)
returns boolean language sql stable security invoker set search_path='' as $partner_enabled$
 select pitacco_private.marketplace_99food_admission_ready_v2(p_connection,p_store)
 and exists(select 1 from pitacco_private.marketplace_99food_runtime_v2 rt where rt.connection_id=p_connection and rt.native_enabled and rt.partner_enabled);
$partner_enabled$;
revoke all on function pitacco_private.marketplace_99food_partner_enabled_v2(uuid,uuid) from public,anon,authenticated,service_role;

create function pitacco_private.marketplace_99food_complete_native_v2(
 p_connection uuid,p_store uuid,p_external text,p_request uuid,p_event bigint,p_observed bigint
) returns text language plpgsql security invoker set search_path='' as $complete$
declare s uuid:=p_store;
 o public.orders%rowtype; cutoff timestamptz;
begin
 if p_external is null or p_external!~'^[1-9][0-9]{0,18}$' or p_request is null
 or p_event is null or p_event<=0 or p_event>extract(epoch from clock_timestamp())+30
 or p_observed is null or p_observed not between extract(epoch from clock_timestamp())-30 and extract(epoch from clock_timestamp())+5
 then return 'review';end if;
 select rt.cutover_at into cutoff from pitacco_private.marketplace_99food_runtime_v2 rt
 where rt.connection_id=p_connection and pitacco_private.marketplace_99food_partner_enabled_v2(p_connection,s) for share;
 if not found then return 'disabled';end if;
 if p_event<extract(epoch from cutoff) then return 'review';end if;
 select p.* into o from public.orders p join pitacco_private.food99_production_admissions a
 on a.order_id=p.id and a.store_id=p.store_id and a.request_id=p.request_id
 where a.store_id=s and a.provider_order_id=p_external and a.request_id=p_request
 and p.source='99food' and p.created_at>=cutoff and p.receipt->>'external_order_id'=p_external
 and pitacco_private.marketplace_99food_resolve_order_v2(p.id,p.store_id)->>'connection_id'=p_connection::text
 and p.receipt->>'provider_finance_state' is distinct from 'unreconciled'
 and pitacco_private.food99_native_financial_basis(p.receipt) is not null for update of p;
 if not found then return 'not_admitted';end if;
 if o.status='accepted' and o.preparation_status='completed' and o.receipt->'provider_status'='600'::jsonb
 then return 'duplicate';end if;
 if o.status not in ('pending','accepted') or o.preparation_status='completed'
 or o.receipt->'provider_status' not in ('100'::jsonb,'200'::jsonb,'400'::jsonb,'500'::jsonb)
 or exists(select 1 from public.deliveries d where d.order_id=o.id)
 or exists(select 1 from pitacco_private.food99_production_actions j where j.order_id=o.id and j.action='cancel' and j.state in ('reserved','acknowledged'))
 then return 'review';end if;
 update public.orders set status='accepted',preparation_status='completed',
 accepted_at=coalesce(accepted_at,clock_timestamp()),
 receipt=receipt||jsonb_build_object('provider_status',600,'provider_native_completion_confirmed_at',clock_timestamp())
 where id=o.id;
 update pitacco_private.food99_production_actions set state='review',provider_status=600
 where order_id=o.id and state='queued';
 insert into public.operation_audit(store_id,order_id,action,details)
 values(s,o.id,'99food_production_native_completed',jsonb_build_object('provider_status',600,'official_observed_epoch',p_observed));
 return 'advance';
end $complete$;

-- Reconcile an official native accept without repeating provider POST.
-- Exact scoped binding and existing admission are mandatory.
create function pitacco_private.marketplace_99food_reconcile_native_accept_v2(
 p_connection uuid,p_store uuid,p_external text,p_request uuid,p_status integer,p_observed bigint
) returns text language plpgsql security invoker set search_path='' as $native_accept$
declare o public.orders%rowtype;
begin
 if p_external is null or p_external!~'^[1-9][0-9]{0,18}$' or p_request is null
 or p_status is null or p_status not in (200,400,500)
 or p_observed is null or p_observed not between extract(epoch from clock_timestamp())-30 and extract(epoch from clock_timestamp())+5
 then return 'review';end if;
 select p.* into o from public.orders p
 join pitacco_private.food99_production_admissions a on a.order_id=p.id and a.store_id=p.store_id and a.request_id=p.request_id
 join pitacco_private.marketplace_99food_runtime_v2 rt on rt.connection_id=p_connection and p.created_at>=rt.cutover_at
 where p.store_id=p_store and p.source='99food' and a.provider_order_id=p_external and p.request_id=p_request
 and p.receipt->>'external_order_id'=p_external and p.receipt->>'environment'='production'
 and p.receipt->>'logistics'='marketplace' and p.receipt->'is_test'='false'::jsonb
 and p.receipt->'test'='false'::jsonb and p.receipt->'provider_sandbox'='false'::jsonb
 and pitacco_private.marketplace_99food_partner_enabled_v2(p_connection,p_store)
 and pitacco_private.marketplace_99food_resolve_order_v2(p.id,p.store_id)->>'connection_id'=p_connection::text
 and p.receipt->>'provider_finance_state' is distinct from 'unreconciled'
 and pitacco_private.food99_native_financial_basis(p.receipt) is not null for update of p;
 if not found then return 'not_admitted';end if;
 if o.status='accepted' and o.receipt->'provider_status'=to_jsonb(p_status) then return 'duplicate';end if;
 if o.status is distinct from 'pending' or o.preparation_status is distinct from 'preparing'
 or o.receipt->'provider_status' is distinct from '100'::jsonb
 or exists(select 1 from public.deliveries d where d.order_id=o.id)
 or exists(select 1 from pitacco_private.food99_production_actions j where j.order_id=o.id
 and (j.state in ('reserved','acknowledged','uncertain') or j.action<>'confirm'))
 then return 'review';end if;
 update public.orders set status='accepted',
 preparation_status=case when p_status=200 then 'preparing' else 'ready' end,
 accepted_at=coalesce(accepted_at,clock_timestamp()),
 receipt=receipt||jsonb_build_object('provider_status',p_status,
 'provider_accept_confirmed_at',clock_timestamp(),
 'provider_external_accept_reconciled',true,
 'provider_recovered_accepted',p_status=200 and o.created_at>=clock_timestamp()-interval '5 minutes')
 where id=o.id;
 update pitacco_private.food99_production_actions set state='review',provider_status=p_status
 where order_id=o.id and action='confirm' and state='queued';
 insert into public.operation_audit(store_id,order_id,action,details)
 values(p_store,o.id,'99food_production_external_accept_reconciled',jsonb_build_object('provider_status',p_status,'official_observed_epoch',p_observed,'provider_post_sent',false));
 return 'advance';
end $native_accept$;
revoke all on function pitacco_private.marketplace_99food_reconcile_native_accept_v2(uuid,uuid,text,uuid,integer,bigint) from public,anon,authenticated,service_role;

create function pitacco_private.marketplace_99food_record_partner_v2(
 p_connection uuid,p_store uuid,p_external text,p_request uuid,p_event bigint,p_delivery integer,p_status integer,p_observed bigint
) returns text language plpgsql security invoker set search_path='' as $partner$
declare s uuid:=p_store;
 oid uuid; previous pitacco_private.food99_production_partner_status%rowtype;
 next_state text; terminal boolean; was_terminal boolean; cutoff timestamptz;
begin
 if p_external is null or p_external!~'^[1-9][0-9]{0,18}$' or p_request is null
 or p_event is null or p_event<=0 or p_event>extract(epoch from clock_timestamp())+30
 or p_observed is null or p_observed not between extract(epoch from clock_timestamp())-30 and extract(epoch from clock_timestamp())+5
 or p_delivery is null or p_delivery not in (120,130,140,150,160,170,180,190)
 or p_status is null or p_status not in (100,200,400,500,600,901,902,903,921,922,923,941,942,943,944,945,946,961,971,981)
 then return 'review';end if;
 select rt.cutover_at into cutoff from pitacco_private.marketplace_99food_runtime_v2 rt
 where rt.connection_id=p_connection and pitacco_private.marketplace_99food_partner_enabled_v2(p_connection,s) for share;
 if not found then return 'disabled';end if;
 if p_event<extract(epoch from cutoff) then return 'review';end if;
 select o.id into oid from public.orders o join pitacco_private.food99_production_admissions a
 on a.order_id=o.id and a.store_id=o.store_id and a.request_id=o.request_id
 where a.store_id=s and a.provider_order_id=p_external and a.request_id=p_request
 and o.source='99food' and o.created_at>=cutoff
 and o.receipt->>'external_order_id'=p_external and o.receipt->>'environment'='production'
 and o.receipt->>'logistics'='marketplace' and o.receipt->'is_test'='false'::jsonb
 and o.receipt->'test'='false'::jsonb and o.receipt->'provider_sandbox'='false'::jsonb
 and pitacco_private.marketplace_99food_resolve_order_v2(o.id,o.store_id)->>'connection_id'=p_connection::text for update of o;
 if not found then return 'not_admitted';end if;
 if p_status in (200,400,500) then
  perform pitacco_private.marketplace_99food_reconcile_native_accept_v2(p_connection,s,p_external,p_request,p_status,p_observed);
 end if;
 if p_status=600 and exists(select 1 from public.orders where id=oid and receipt->>'provider_finance_state' is distinct from 'unreconciled' and pitacco_private.food99_native_financial_basis(receipt) is not null) then
  if pitacco_private.marketplace_99food_complete_native_v2(p_connection,s,p_external,p_request,p_event,p_observed) not in ('advance','duplicate') then
   return 'review';end if;
 end if;
 terminal:=p_status not in (100,200,400,500);
 next_state:=case when p_status=600 then 'delivered' when terminal then 'attention'
 else case p_delivery when 120 then 'courier_on_way' when 130 then 'courier_arrived'
 when 140 then 'in_delivery' when 150 then 'customer_arrived' when 160 then 'checking'
 when 180 then 'reassigning' else 'attention' end end;
 select * into previous from pitacco_private.food99_production_partner_status where order_id=oid;
 if found then
  was_terminal:=previous.provider_order_status not in (100,200,400,500);
  if was_terminal then
   if previous.provider_order_status=p_status then return 'duplicate';end if;
   return 'review';
  end if;
  if terminal then p_event:=greatest(p_event,previous.provider_timestamp);
  elsif p_event<previous.provider_timestamp then return 'stale';
  elsif p_event=previous.provider_timestamp then
   if previous.provider_order_status=p_status and previous.provider_delivery_status=p_delivery then return 'duplicate';end if;
   return 'review';
  end if;
 end if;
 insert into pitacco_private.food99_production_partner_status(order_id,provider_timestamp,provider_delivery_status,provider_order_status,state)
 values(oid,p_event,p_delivery,p_status,next_state)
 on conflict(order_id) do update set provider_timestamp=excluded.provider_timestamp,
 provider_delivery_status=excluded.provider_delivery_status,provider_order_status=excluded.provider_order_status,
 state=excluded.state,observed_at=clock_timestamp();
 return 'advance';
end $partner$;

create function pitacco_private.marketplace_99food_record_rider_v2(
 p_connection uuid,p_store uuid,p_external text,p_request uuid,p_event bigint,p_delivery integer,p_status integer,p_observed bigint,p_name text,p_phone text
) returns text language plpgsql security invoker set search_path='' as $rider$
declare s uuid:=p_store;
 oid uuid; cutoff timestamptz; previous pitacco_private.food99_production_rider%rowtype;
begin
 if p_external is null or p_external!~'^[1-9][0-9]{0,18}$' or p_request is null
 or p_event is null or p_event<=0 or p_event>extract(epoch from clock_timestamp())+30
 or p_observed is null or p_observed not between extract(epoch from clock_timestamp())-30 and extract(epoch from clock_timestamp())+5
 or p_delivery is null or p_delivery not in (120,130,140,150,160,170,180,190)
 or p_status is null or p_status not in (100,200,400,500,600,901,902,903,921,922,923,941,942,943,944,945,946,961,971,981)
 then return 'review';end if;
 select rt.cutover_at into cutoff from pitacco_private.marketplace_99food_runtime_v2 rt
 where rt.connection_id=p_connection and pitacco_private.marketplace_99food_partner_enabled_v2(p_connection,s) for share;
 if not found then return 'disabled';end if;
 if p_event<extract(epoch from cutoff) then return 'review';end if;
 select o.id into oid from public.orders o join pitacco_private.food99_production_admissions a
 on a.order_id=o.id and a.store_id=o.store_id and a.request_id=o.request_id
 where a.store_id=s and a.provider_order_id=p_external and a.request_id=p_request
 and o.source='99food' and o.created_at>=cutoff and o.receipt->>'external_order_id'=p_external
 and o.receipt->>'environment'='production' and o.receipt->>'logistics'='marketplace'
 and o.receipt->'is_test'='false'::jsonb and o.receipt->'test'='false'::jsonb and o.receipt->'provider_sandbox'='false'::jsonb
 and pitacco_private.marketplace_99food_resolve_order_v2(o.id,o.store_id)->>'connection_id'=p_connection::text for update of o;
 if not found then return 'not_admitted';end if;
 -- A terminal order never exposes an active contact. Reassignment clears it.
 if p_delivery=180 or p_status not in (100,200,400,500) then p_name:=null;p_phone:=null;end if;
 if p_name is not null and (char_length(p_name)>160 or p_name~'[[:cntrl:]]') then p_name:=null;end if;
 if p_phone is not null and p_phone!~'^\+?[0-9]{8,15}$' then p_phone:=null;end if;
 select * into previous from pitacco_private.food99_production_rider where order_id=oid;
 if found and previous.event_at>p_event then return 'stale';end if;
 if found and previous.event_at=p_event and p_status in (100,200,400,500) then
  if previous.rider_name is not distinct from p_name and previous.rider_phone is not distinct from p_phone then return 'duplicate';end if;
  -- Two different identities at the same timestamp: fail closed.
  p_name:=null;p_phone:=null;
 end if;
 insert into pitacco_private.food99_production_rider(order_id,event_at,rider_name,rider_phone)
 values(oid,p_event,p_name,p_phone)
 on conflict(order_id) do update set event_at=excluded.event_at,rider_name=excluded.rider_name,rider_phone=excluded.rider_phone;
 return 'advance';
end $rider$;


-- Source: schema_candidate.sql lines 1931-1947
create function pitacco_private.marketplace_99food_payment_ready_v2(p_receipt jsonb,p_total numeric,p_courier uuid)
returns boolean language sql stable security invoker set search_path='' as $pay_ready$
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
$pay_ready$;
revoke all on function pitacco_private.marketplace_99food_payment_ready_v2(jsonb,numeric,uuid) from public,anon,authenticated,service_role;


-- Source: schema_candidate.sql lines 2004-2147
revoke all on function pitacco_private.marketplace_99food_complete_native_v2(uuid,uuid,text,uuid,bigint,bigint),
 pitacco_private.marketplace_99food_record_partner_v2(uuid,uuid,text,uuid,bigint,integer,integer,bigint),
 pitacco_private.marketplace_99food_record_rider_v2(uuid,uuid,text,uuid,bigint,integer,integer,bigint,text,text)
 from public,anon,authenticated,service_role;

-- Bind every own-fleet journal operation to the same order, account and
-- authenticated actor. All physical custody, payment and PIN checks remain
-- in the canonical production functions.
create function pitacco_private.marketplace_99food_delivery_bound_v2(p_delivery uuid,p_actor uuid,p_connection uuid,p_store uuid)
returns boolean language sql stable security invoker set search_path='' as $delivery_bound$
 select exists(select 1 from public.deliveries d
 join public.couriers c on c.id=d.courier_id and c.store_id=d.store_id and c.user_id=p_actor and c.active and c.fleet_type='propria'
 join auth.users u on u.id=c.user_id
 join pitacco_private.marketplace_order_identity_v2 x on x.order_id=d.order_id and x.store_id=d.store_id
 where d.id=p_delivery and d.store_id=p_store and x.connection_id=p_connection and d.source='99food' and d.logistics_provider='loja'
 and (u.banned_until is null or u.banned_until<=now())
 and pitacco_private.marketplace_99food_persisted_scope_v2(d.order_id,d.store_id));
$delivery_bound$;
create function pitacco_private.marketplace_99food_own_bound_v2(p_id uuid,p_connection uuid,p_store uuid)
returns boolean language sql stable security invoker set search_path='' as $own_bound$
 select exists(select 1 from pitacco_private.food99_production_own_journal j
 join pitacco_private.marketplace_order_identity_v2 x on x.order_id=j.order_id and x.store_id=j.store_id
 where j.id=p_id and j.store_id=p_store and x.connection_id=p_connection and pitacco_private.marketplace_99food_persisted_scope_v2(j.order_id,j.store_id));
$own_bound$;
create function pitacco_private.marketplace_99food_own_reserve_v2(p_delivery uuid,p_actor uuid,p_connection uuid,p_store uuid,p_action text,p_expected integer)
returns uuid language plpgsql security invoker set search_path='' as $own_reserve$
begin
 if not pitacco_private.marketplace_99food_delivery_bound_v2(p_delivery,p_actor,p_connection,p_store) then return null;end if;
 return pitacco_private.food99_prod_own_reserve(p_delivery,p_actor,p_action,p_expected);
end $own_reserve$;
create function pitacco_private.marketplace_99food_own_can_send_v2(p_id uuid,p_delivery uuid,p_actor uuid,p_connection uuid,p_store uuid,p_action text,p_expected integer)
returns boolean language sql security invoker set search_path='' as $own_send$
 select pitacco_private.marketplace_99food_own_bound_v2(p_id,p_connection,p_store)
 and pitacco_private.marketplace_99food_delivery_bound_v2(p_delivery,p_actor,p_connection,p_store)
 and pitacco_private.food99_prod_own_can_send(p_id,p_delivery,p_actor,p_action,p_expected);
$own_send$;
create function pitacco_private.marketplace_99food_own_record_v2(p_id uuid,p_connection uuid,p_store uuid,p_state text,p_errno integer)
returns boolean language plpgsql security invoker set search_path='' as $own_record$
begin
 if not pitacco_private.marketplace_99food_own_bound_v2(p_id,p_connection,p_store) then return false;end if;
 return pitacco_private.food99_prod_own_record(p_id,p_state,p_errno);
end $own_record$;
create function pitacco_private.marketplace_99food_own_reject_v2(p_id uuid,p_connection uuid,p_store uuid,p_status integer,p_errno integer)
returns boolean language plpgsql security invoker set search_path='' as $own_reject$
begin
 if not pitacco_private.marketplace_99food_own_bound_v2(p_id,p_connection,p_store) then return false;end if;
 return pitacco_private.food99_prod_own_reject_code(p_id,p_status,p_errno);
end $own_reject$;
create function pitacco_private.marketplace_99food_own_track_v2(p_id uuid,p_connection uuid,p_store uuid)
returns boolean language plpgsql security invoker set search_path='' as $own_track$
begin
 if not pitacco_private.marketplace_99food_own_bound_v2(p_id,p_connection,p_store) then return false;end if;
 return pitacco_private.food99_prod_own_commit_track(p_id);
end $own_track$;
create function pitacco_private.marketplace_99food_own_commit_v2(p_id uuid,p_delivery uuid,p_actor uuid,p_connection uuid,p_store uuid,p_status integer,p_observed bigint,p_code boolean)
returns boolean language plpgsql security invoker set search_path='' as $own_commit$
begin
 if not pitacco_private.marketplace_99food_own_bound_v2(p_id,p_connection,p_store)
 or not pitacco_private.marketplace_99food_delivery_bound_v2(p_delivery,p_actor,p_connection,p_store) then return false;end if;
 if p_code is true then return pitacco_private.food99_prod_own_commit_code(p_id,p_delivery,p_actor,p_status,p_observed);end if;
 if p_code is false then return pitacco_private.food99_prod_own_commit_dispatch(p_id,p_delivery,p_actor,p_status,p_observed);end if;
 return false;
end $own_commit$;
revoke all on function pitacco_private.marketplace_99food_delivery_bound_v2(uuid,uuid,uuid,uuid),
 pitacco_private.marketplace_99food_own_bound_v2(uuid,uuid,uuid),
 pitacco_private.marketplace_99food_own_reserve_v2(uuid,uuid,uuid,uuid,text,integer),
 pitacco_private.marketplace_99food_own_can_send_v2(uuid,uuid,uuid,uuid,uuid,text,integer),
 pitacco_private.marketplace_99food_own_record_v2(uuid,uuid,uuid,text,integer),
 pitacco_private.marketplace_99food_own_reject_v2(uuid,uuid,uuid,integer,integer),
 pitacco_private.marketplace_99food_own_track_v2(uuid,uuid,uuid),
 pitacco_private.marketplace_99food_own_commit_v2(uuid,uuid,uuid,uuid,uuid,integer,bigint,boolean)
 from public,anon,authenticated,service_role;

-- Private host inventory. No tokens or secrets leave the vault. Only
-- explicitly enrolled production accounts with an admission gate qualify.
create function pitacco_private.marketplace_99food_runtime_registry_v2()
returns jsonb language sql stable security invoker set search_path='' as $runtime_registry$
 select coalesce(jsonb_agg(jsonb_build_object(
 'store_id',c.store_id,'connection_id',c.id,'app_id',s.app_id,'app_shop_id',s.app_shop_id,
 'shop_id',c.external_shop_id,'slot',c.slot,'environment','production','authorized',true,
 'cutover',floor(extract(epoch from rt.cutover_at))::bigint,
 'actions',rt.actions_enabled,'logistics',rt.own_logistics_enabled and rt.delivery_enabled)
 order by c.store_id,c.slot),'[]'::jsonb)
 from pitacco_private.marketplace_connections_v2 c
 join pitacco_private.marketplace_99food_scope_v2 s on s.connection_id=c.id and s.store_id=c.store_id
 join pitacco_private.marketplace_99food_runtime_v2 rt on rt.connection_id=c.id
 where pitacco_private.marketplace_99food_admission_ready_v2(c.id,c.store_id);
$runtime_registry$;
revoke all on function pitacco_private.marketplace_99food_runtime_registry_v2() from public,anon,authenticated,service_role;

-- Owner-only per-store inventory; no provider credentials, raw events,
-- customer details or image digests. SQL switches are not a live VPS heartbeat.
create function public.pitacco_owner_marketplace_diagnostics_v2(p_store uuid,p_provider text)
returns jsonb language plpgsql stable security definer set search_path='' as $owner_marketplace_diag$
begin
 if auth.uid() is null or not exists(select 1 from pitacco_private.platform_owner where user_id=auth.uid()) then
  raise exception 'Sem permissão' using errcode='42501';end if;
 if p_provider is null or p_provider not in ('ifood','99food') then raise exception 'Canal inválido';end if;
 if not exists(select 1 from public.stores where id=p_store) then raise exception 'Loja indisponível';end if;
 return jsonb_build_object('configured',exists(select 1 from pitacco_private.marketplace_intake_rollout_v2 where store_id=p_store and provider=p_provider),
 'rollout_enabled',coalesce((select enabled from pitacco_private.marketplace_intake_rollout_v2 where store_id=p_store and provider=p_provider),false),
 'accounts',coalesce((select jsonb_agg(jsonb_build_object(
 'connection_id',c.id,'slot',c.slot,'name',r.name,'state',c.state,'has_logo',r.logo_sha256 is not null,
 'external_shop_id',c.external_shop_id,
 'authorization_registered',case when p_provider='ifood' then exists(select 1 from pitacco_private.ifood_merchants m where m.store_id=p_store and m.merchant_id::text=c.external_shop_id and not m.test_only and m.enabled)
 else exists(select 1 from pitacco_private.marketplace_99food_scope_v2 s where s.connection_id=c.id and s.enabled) end,
 'admission_enabled',case when p_provider='99food' then coalesce(rt.admission_enabled,false) else null end,
 'actions_enabled',case when p_provider='99food' then coalesce(rt.actions_enabled,false) else null end,
 'own_logistics_enabled',case when p_provider='99food' then coalesce(rt.own_logistics_enabled,false) else null end,
 'orders_count',(select count(*) from pitacco_private.marketplace_order_identity_v2 x where x.connection_id=c.id and x.store_id=p_store),
 'pending_actions',case when p_provider='99food' then (select count(*) from pitacco_private.food99_production_actions q join pitacco_private.marketplace_order_identity_v2 x on x.order_id=q.order_id and x.store_id=q.store_id where x.connection_id=c.id and q.state in ('queued','reserved','acknowledged','uncertain','review')) else null end)
 order by c.slot)
 from pitacco_private.marketplace_connections_v2 c
 left join pitacco_private.marketplace_brand_current_v2 cur on cur.connection_id=c.id
 left join pitacco_private.marketplace_brand_revisions_v2 r on r.revision=cur.revision
 left join pitacco_private.marketplace_99food_runtime_v2 rt on rt.connection_id=c.id
 where c.store_id=p_store and c.provider=p_provider and c.environment='production' and c.state<>'retired'),'[]'::jsonb));
end $owner_marketplace_diag$;
revoke all on function public.pitacco_owner_marketplace_diagnostics_v2(uuid,text) from public,anon,authenticated,service_role;

-- Any NEW print job (including canonical reprint) derives its brand from
-- the durable order binding, not from current brand, client receipt or store.
-- Do not rewrite queued/printed jobs or manufacture new jobs.
create function pitacco_private.marketplace_print_snapshot_v2()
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

-- Source: schema_candidate.sql lines 2154-2200
create function pitacco_private.marketplace_99food_external_stage_v2(
 p_connection uuid,p_store uuid,p_external text,p_request uuid,p_status integer,p_observed bigint
) returns text language plpgsql security invoker set search_path='' as $external_stage$
declare o public.orders%rowtype; act text;
begin
 if p_external is null or p_external!~'^[1-9][0-9]{0,18}$' or p_request is null
 or p_status is null or p_status not in (200,400,500)
 or p_observed is null or p_observed not between extract(epoch from clock_timestamp())-30 and extract(epoch from clock_timestamp())+5
 then return 'review';end if;
 select p.* into o from public.orders p
 join pitacco_private.food99_production_admissions a on a.order_id=p.id and a.store_id=p.store_id and a.request_id=p.request_id
 cross join lateral pitacco_private.marketplace_99food_action_gate_v2(p.id) g
 where p.store_id=p_store and p.source='99food' and a.provider_order_id=p_external and p.request_id=p_request
 and p.created_at>=g.cutover_at and p.receipt->>'external_order_id'=p_external
 and p.receipt->>'logistics' in ('loja','marketplace')
 and pitacco_private.marketplace_99food_resolve_order_v2(p.id,p.store_id)->>'connection_id'=p_connection::text
 for update of p;
 if not found then return 'not_admitted';end if;
 if o.status='accepted' and o.receipt->'provider_status'=to_jsonb(p_status) then return 'duplicate';end if;
 if o.status='pending' and o.preparation_status='preparing' and o.receipt->'provider_status'='100'::jsonb
 and p_status=200 then act:='confirm';
 elsif o.status='accepted' and o.preparation_status='preparing' and o.receipt->'provider_status'='200'::jsonb
 and o.receipt->>'logistics'='marketplace' and p_status in (400,500) then act:='ready';
 else return 'review_stage';end if;
 if exists(select 1 from public.deliveries d where d.order_id=o.id)
 or exists(select 1 from pitacco_private.food99_production_actions j where j.order_id=o.id
 and ((j.action=act and (j.state not in ('queued','review') or j.reserved_at is not null or j.acknowledged_at is not null))
 or (j.action<>act and j.state<>'committed' and not(j.action='confirm' and j.state='review' and j.reserved_at is null and j.acknowledged_at is null and o.receipt->'provider_external_accept_reconciled'='true'::jsonb))))
 then return 'review_journal';end if;
 if act='confirm' then
  update public.orders set status='accepted',accepted_at=coalesce(accepted_at,clock_timestamp()),
   receipt=receipt||jsonb_build_object('provider_status',200,'provider_accept_confirmed_at',clock_timestamp(),
   'provider_external_accept_reconciled',true,'provider_recovered_accepted',o.created_at>=clock_timestamp()-interval '10 minutes')
   where id=o.id;
 else
  update public.orders set preparation_status='ready',
   receipt=receipt||jsonb_build_object('provider_status',p_status,'provider_ready_confirmed_at',clock_timestamp(),'provider_external_ready_reconciled',true)
   where id=o.id;
 end if;
 update pitacco_private.food99_production_actions set state='review',provider_status=p_status
 where order_id=o.id and action=act and state='queued' and reserved_at is null;
 insert into public.operation_audit(store_id,order_id,action,details)
 values(p_store,o.id,'99food_external_stage_reconciled',jsonb_build_object('stage',act,'provider_status',p_status,'observed_epoch',p_observed,'provider_post_sent',false));
 return 'advance_'||act;
end $external_stage$;
revoke all on function pitacco_private.marketplace_99food_external_stage_v2(uuid,uuid,text,uuid,integer,bigint) from public,anon,authenticated,service_role;


-- Source: schema_candidate_own_completion.sql lines 85-109
create function pitacco_private.marketplace_99food_own_deadline_v2()
returns trigger language plpgsql security definer set search_path='' as $deadline$
declare o public.orders%rowtype; due timestamptz;
begin
 if new.deliver_by is not null or new.source is distinct from '99food'
 or new.logistics_provider is distinct from 'loja' then return new;end if;
 select p.* into o from public.orders p
 join pitacco_private.marketplace_order_identity_v2 x on x.order_id=p.id and x.store_id=p.store_id
 join pitacco_private.food99_production_admissions a on a.order_id=p.id and a.store_id=p.store_id and a.request_id=p.request_id
 and a.provider_order_id=p.receipt->>'external_order_id'
 where p.id=new.order_id and p.store_id=new.store_id and p.source='99food'
 and x.provider='99food' and x.environment='production'
 and p.receipt->>'marketplace_connection_id'=x.connection_id::text
 and p.receipt->>'environment'='production' and p.receipt->>'logistics'='loja'
 and p.receipt->'provider_sandbox'='false'::jsonb and p.receipt->'is_test'='false'::jsonb and p.receipt->'test'='false'::jsonb
 and pitacco_private.marketplace_99food_persisted_scope_v2(p.id,p.store_id);
 if not found then return new;end if;
 if nullif(o.receipt#>>'{delivery_eta,latest_at}','') is not null then
  begin due:=(o.receipt#>>'{delivery_eta,latest_at}')::timestamptz;
  exception when invalid_datetime_format or datetime_field_overflow then due:=null;end;
 end if;
 new.deliver_by:=coalesce(due,o.created_at+interval '35 minutes');
 return new;
end $deadline$;
revoke all on function pitacco_private.marketplace_99food_own_deadline_v2() from public,anon,authenticated,service_role;

-- Source: schema_candidate_operational_finance.sql lines 1-92
-- Rehearsal only. Scope-specific ledger prevents legacy workers from
-- claiming new accounts' orders. Never install this file directly in production.
-- Operational admission is standard for every verified and released account.
-- The existing authorization, scope, rollout, admission and commercial gates
-- still block pending/revoked/unreleased connections. This is NOT activation
-- of the host, and finance workers must be validated before rollout.
-- Explicit false remains available as an emergency operator kill switch.
alter table pitacco_private.marketplace_99food_runtime_v2 add column operational_admission_enabled boolean not null default true;
create table pitacco_private.marketplace_99food_operational_finance_v2 (
 order_id uuid primary key references public.orders(id) deferrable initially deferred,
 connection_id uuid not null references pitacco_private.marketplace_connections_v2(id),
 store_id uuid not null references public.stores(id),
 provider_order_id text not null check(provider_order_id~'^[1-9][0-9]{0,18}$'),
 request_id uuid not null unique,
 event_digest text not null check(event_digest~'^[a-f0-9]{64}$'),
 state text not null default 'unreconciled' check(state in ('unreconciled','verified')),
 created_at timestamptz not null default clock_timestamp(),
 operational_payment_patch jsonb, operational_payment_verified_at timestamptz,
 payment_attempts bigint not null default 0, next_payment_at timestamptz not null default clock_timestamp(),
 reconciled_at timestamptz, reconciliation_patch jsonb,
 reconcile_attempts bigint not null default 0, next_reconcile_at timestamptz not null default clock_timestamp(),
 unique(connection_id,provider_order_id),
 check((operational_payment_patch is null)=(operational_payment_verified_at is null)),
 check((state='verified')=(reconciled_at is not null and reconciliation_patch is not null))
);
alter table pitacco_private.marketplace_99food_operational_finance_v2 enable row level security;
revoke all on pitacco_private.marketplace_99food_operational_finance_v2 from public,anon,authenticated,service_role;
CREATE OR REPLACE FUNCTION pitacco_private.marketplace_99food_operational_guard_v2()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare f pitacco_private.marketplace_99food_operational_finance_v2%rowtype; k text;
 keys constant text[]:=array['payment','payment_online','payment_status','collect_on_delivery','payment_on_delivery',
 'amount_to_collect','provider_platform_payment_on_delivery','provider_platform_store_collection','change_for',
 'provider_pay_channel','provider_operational_payment_verified','provider_payment_review'];
begin
 select * into f from pitacco_private.marketplace_99food_operational_finance_v2 where order_id=new.id;
 if found then
  if f.store_id is distinct from new.store_id or f.request_id is distinct from new.request_id
   or new.source is distinct from '99food' or new.receipt->>'source' is distinct from '99food'
   or new.receipt->>'environment' is distinct from 'production'
   or new.receipt->>'external_order_id' is distinct from f.provider_order_id
   or new.receipt->>'marketplace_connection_id' is distinct from f.connection_id::text
   or not exists(select 1 from pitacco_private.marketplace_connections_v2 c
     join pitacco_private.marketplace_99food_scope_v2 s on s.connection_id=c.id and s.store_id=c.store_id
     where c.id=f.connection_id and c.store_id=f.store_id and c.provider='99food' and c.environment='production'
     and c.external_shop_id=new.receipt->>'provider_shop_id'
     and s.app_id=new.receipt->>'provider_app_id' and s.app_shop_id=new.receipt->>'provider_app_shop_id')
   or new.receipt->'is_test' is distinct from 'false'::jsonb
   or new.receipt->'test' is distinct from 'false'::jsonb
   or new.receipt->'provider_sandbox' is distinct from 'false'::jsonb
   then raise exception '99FOOD_OPERATIONAL_IDENTITY' using errcode='23514';end if;
  if tg_op='UPDATE' and (old.receipt->'items' is distinct from new.receipt->'items'
   or old.receipt->'logistics' is distinct from new.receipt->'logistics'
   or old.receipt->'display_number' is distinct from new.receipt->'display_number')
   then raise exception '99FOOD_OPERATIONAL_CONTENT_CHANGED' using errcode='23514';end if;
  if f.state='unreconciled' then
   if new.gross is not null or new.fees is not null
    or new.receipt->>'provider_finance_state' is distinct from 'unreconciled'
    or new.receipt->'provider_operational_verified' is distinct from 'true'::jsonb
    or new.receipt->'provider_settlement_unverified' is distinct from 'true'::jsonb
    then raise exception '99FOOD_UNVERIFIED_MONEY' using errcode='23514';end if;
   if f.operational_payment_patch is null then
    if new.receipt->'provider_payment_review' is distinct from 'true'::jsonb
    or new.receipt->>'payment_status' is distinct from 'unknown'
    or new.receipt->>'payment' is not null or new.receipt->>'amount_to_collect' is not null
    or new.receipt->>'payment_online' is not null or new.receipt->>'payment_on_delivery' is not null
    or new.receipt->>'collect_on_delivery' is not null
    or new.receipt->'provider_operational_payment_verified'='true'::jsonb
    then raise exception '99FOOD_UNVERIFIED_PAYMENT' using errcode='23514';end if;
   else
    foreach k in array keys loop
     if new.receipt->k is distinct from f.operational_payment_patch->k then
      raise exception '99FOOD_OPERATIONAL_PAYMENT_CHANGED' using errcode='23514';
     end if;
    end loop;
   end if;
  elsif new.gross is null or new.fees is null
    or new.receipt->>'provider_finance_state' is distinct from 'verified'
    then raise exception '99FOOD_VERIFIED_MONEY_REQUIRED' using errcode='23514';
  end if;
 elsif (new.receipt?'marketplace_connection_id' or (tg_op='UPDATE' and old.receipt?'marketplace_connection_id'))
 and (new.gross is null or new.fees is null or new.receipt->>'provider_finance_state'='unreconciled'
  or new.receipt->'provider_operational_payment_verified'='true'::jsonb)
  then raise exception '99FOOD_UNAUTHORIZED_UNKNOWN_MONEY' using errcode='23514';
 end if;
 return new;
end $function$
;
revoke all on function pitacco_private.marketplace_99food_operational_guard_v2() from public,anon,authenticated,service_role;

-- Source: schema_candidate_operational_finance.sql lines 94-543
create function pitacco_private.marketplace_99food_admit_operational_v2(p_connection uuid,p_store uuid, p_request uuid, p_event_digest text, p_event_time bigint, p_receipt jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare oid text; prev pitacco_private.food99_production_admissions%rowtype;
 cutoff timestamptz; recovered boolean; new_order uuid; existing public.orders%rowtype;
 scope_app text; scope_app_shop text; scope_shop text; native_enabled boolean;
begin
 select rt.cutover_at,s.app_id,s.app_shop_id,c.external_shop_id,rt.native_enabled and rt.partner_enabled
 into cutoff,scope_app,scope_app_shop,scope_shop,native_enabled
 from pitacco_private.marketplace_connections_v2 c
 join pitacco_private.marketplace_99food_scope_v2 s on s.connection_id=c.id and s.store_id=c.store_id
 join pitacco_private.marketplace_99food_runtime_v2 rt on rt.connection_id=c.id
 join pitacco_private.marketplace_intake_rollout_v2 ro on ro.store_id=c.store_id and ro.provider=c.provider
 where c.id=p_connection and c.store_id=p_store and c.provider='99food' and c.environment='production'
 and c.state='authorized' and s.enabled and ro.enabled and rt.admission_enabled and rt.operational_admission_enabled
 for update of c for share of s,rt,ro;
 if not found then raise exception '99FOOD_OPERATIONAL_DISABLED';end if;
 recovered:=coalesce(p_receipt->'provider_status'='200'::jsonb,false);
 if p_request is null or coalesce(p_event_digest,'') !~ '^[a-f0-9]{64}$'
 or p_event_time is null or p_event_time<extract(epoch from cutoff)
 or p_event_time<extract(epoch from clock_timestamp())-(case when recovered then 86400 else 250 end)
 or p_event_time>extract(epoch from clock_timestamp())+30
 or (recovered and (coalesce(p_receipt->>'provider_recovery_observed_epoch','')!~'^[0-9]{10}$'
 or (p_receipt->>'provider_recovery_observed_epoch')::numeric not between extract(epoch from clock_timestamp())-30 and extract(epoch from clock_timestamp())+5))
 then raise exception '99FOOD_OPERATIONAL_EVENT';end if;
 if jsonb_typeof(p_receipt) is distinct from 'object'
 or p_receipt->>'source' is distinct from '99food'
 or p_receipt->>'environment' is distinct from 'production'
 or p_receipt->'is_test' is distinct from 'false'::jsonb
 or p_receipt->'test' is distinct from 'false'::jsonb
 or p_receipt->'provider_sandbox' is distinct from 'false'::jsonb
 or p_receipt->>'provider_app_id' is distinct from scope_app
 or p_receipt->>'provider_shop_id' is distinct from scope_shop
 or p_receipt->>'provider_app_shop_id' is distinct from scope_app_shop
 or p_receipt?'marketplace_connection_id' or p_receipt?'marketplace_identity'
 or p_receipt ?| array['subtotal','discount','total','provider_merchant_rule_basis','delivery_fee_customer','courier_collection','provider_operational_payment_verified']
 or coalesce(p_receipt->>'logistics','') not in ('loja','marketplace','retirada')
 or (p_receipt->'provider_status' is distinct from '100'::jsonb and not recovered)
 or p_receipt->'provider_operational_verified' is distinct from 'true'::jsonb
 or p_receipt->>'provider_finance_state' is distinct from 'unreconciled'
 or p_receipt->'provider_payment_review' is distinct from 'true'::jsonb
 or p_receipt->'provider_settlement_unverified' is distinct from 'true'::jsonb
 or coalesce(p_receipt->>'external_order_id','') !~ '^[1-9][0-9]{0,18}$'
 or coalesce(p_receipt->>'display_number','') !~ '^[1-9][0-9]{0,11}$'
 or p_receipt->>'external_order_number' is distinct from p_receipt->>'display_number'
 or jsonb_typeof(p_receipt->'items') is distinct from 'array'
 then raise exception '99FOOD_OPERATIONAL_RECEIPT';end if;
 if jsonb_array_length(p_receipt->'items') not between 1 and 500
 then raise exception '99FOOD_OPERATIONAL_ITEMS';end if;
 if p_receipt->>'logistics'='marketplace' and native_enabled is not true
 then raise exception '99FOOD_NATIVE_ADMISSION_DISABLED';end if;
 if pitacco_private.control_store_order_gate(p_store)->>'orders_blocked' is distinct from 'false'
 or pitacco_private.control_store_order_gate(p_store)->>'plan_access' is distinct from 'ready'
 then raise exception '99FOOD_PRODUCTION_COMMERCIAL_GATE';end if;
 oid:=p_receipt->>'external_order_id';
 if oid::numeric>9223372036854775807 then raise exception '99FOOD_OPERATIONAL_ID';end if;
 perform pg_advisory_xact_lock(hashtextextended('99food-production:'||p_store::text||':'||oid,0));
 select * into prev from pitacco_private.food99_production_admissions where store_id=p_store and provider_order_id=oid;
 if found then
  if prev.request_id is distinct from p_request or not exists(
 select 1 from pitacco_private.marketplace_99food_operational_finance_v2 f where f.order_id=prev.order_id and f.connection_id=p_connection and f.store_id=p_store
 ) then raise exception '99FOOD_PRODUCTION_REQUEST_CONFLICT';end if;
  return jsonb_build_object('status','duplicate','order_id',prev.order_id);
 end if;
 if exists(select 1 from public.orders where store_id=p_store and
 (request_id=p_request or (source='99food' and receipt->>'external_order_id'=oid)))
 then raise exception '99FOOD_PRODUCTION_EXISTING_ORDER_CONFLICT';end if;
 new_order:=gen_random_uuid();
 insert into pitacco_private.marketplace_99food_operational_finance_v2(order_id,connection_id,store_id,provider_order_id,request_id,event_digest)
 values(new_order,p_connection,p_store,oid,p_request,p_event_digest);
 p_receipt:=p_receipt||jsonb_build_object('marketplace_connection_id',p_connection);
 insert into public.orders(id,store_id,channel,source,status,preparation_status,gross,fees,request_id,receipt)
 values(new_order,p_store,'99Food','99food','pending','preparing',null,null,p_request,p_receipt);
 select * into existing from public.orders where id=new_order;
 if not found or existing.status is distinct from 'pending' or existing.preparation_status is distinct from 'preparing'
 or existing.gross is not null or existing.fees is not null or existing.receipt->>'external_order_id' is distinct from oid
 or exists(select 1 from public.deliveries where order_id=new_order)
 or exists(select 1 from public.print_jobs where order_id=new_order)
 then raise exception '99FOOD_OPERATIONAL_UNEXPECTED_SIDE_EFFECT';end if;
 insert into pitacco_private.food99_production_admissions(store_id,provider_order_id,request_id,order_id,event_digest)
 values(p_store,oid,p_request,new_order,p_event_digest);
 if not pitacco_private.marketplace_99food_project_new_order_v2(new_order,p_store,scope_app,scope_app_shop,scope_shop,oid,p_request,p_event_digest) then raise exception '99FOOD_OPERATIONAL_IDENTITY';end if;
 if recovered then
  update public.orders set status='accepted',accepted_at=clock_timestamp(),
   receipt=receipt||jsonb_build_object('provider_accept_confirmed_at',clock_timestamp(),'provider_recovered_accepted',true)
  where id=new_order;
  if not exists(select 1 from public.orders where id=new_order and status='accepted' and preparation_status='preparing')
   then raise exception '99FOOD_RECOVERY_STATE';end if;
 end if;
 insert into public.operation_audit(store_id,order_id,action,details)
 values(p_store,new_order,'99food_operational_admitted',jsonb_build_object('provider_status',p_receipt->'provider_status','financial_reconciliation','automatic'));
 return jsonb_build_object('status','admitted','order_id',new_order);
end $function$
;
revoke all on function pitacco_private.marketplace_99food_admit_operational_v2(uuid,uuid,uuid,text,bigint,jsonb) from public,anon,authenticated,service_role;
create function pitacco_private.marketplace_99food_verify_operational_payment_v2(p_connection uuid,p_store uuid,p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare
 s constant uuid:=p_store;
 f pitacco_private.marketplace_99food_operational_finance_v2%rowtype;
 o public.orders%rowtype; saved public.orders%rowtype;
 oid text; req uuid; dg text; ep bigint; ps integer; patch jsonb; r jsonb; method text; channel bigint;
 amount numeric; change numeric;
 keys constant text[]:=array['payment','payment_online','payment_status','collect_on_delivery','payment_on_delivery',
 'amount_to_collect','provider_platform_payment_on_delivery','provider_platform_store_collection','change_for',
 'provider_pay_channel','provider_operational_payment_verified','provider_payment_review'];
begin
 if jsonb_typeof(p) is distinct from 'object' or p->>'store_id' is distinct from s::text
 or p->'accounting_authorized' is distinct from 'false'::jsonb or p->'database_write_allowed' is distinct from 'false'::jsonb
 or coalesce(p->>'provider_order_id','')!~'^[1-9][0-9]{0,18}$'
 or coalesce(p->>'event_digest','')!~'^[a-f0-9]{64}$'
 or coalesce(p->>'observed_epoch','')!~'^[0-9]{10}$'
 or coalesce(p->>'provider_status','') not in ('100','200','400','500','600')
 or jsonb_typeof(p->'payment_patch') is distinct from 'object'
 then raise exception 'OP_PAYMENT_SCOPE';end if;
 oid:=p->>'provider_order_id';req:=(p->>'request_id')::uuid;dg:=p->>'event_digest';ep:=(p->>'observed_epoch')::bigint;
 ps:=(p->>'provider_status')::integer;patch:=p->'payment_patch';
 if req is null or ep not between extract(epoch from clock_timestamp())-60 and extract(epoch from clock_timestamp())+5
 or exists(select 1 from jsonb_object_keys(patch) k where not(k=any(keys)))
 or patch->'provider_operational_payment_verified' is distinct from 'true'::jsonb
 or patch->'provider_payment_review' is distinct from 'false'::jsonb
 or jsonb_typeof(patch->'payment_online') is distinct from 'boolean'
 or jsonb_typeof(patch->'collect_on_delivery') is distinct from 'boolean'
 or jsonb_typeof(patch->'payment_on_delivery') is distinct from 'boolean'
 or jsonb_typeof(patch->'provider_platform_payment_on_delivery') is distinct from 'boolean'
 or jsonb_typeof(patch->'amount_to_collect') is distinct from 'number'
 or jsonb_typeof(patch->'provider_pay_channel') is distinct from 'number'
 or coalesce(patch->>'provider_pay_channel','')!~'^[1-9][0-9]{0,12}$'
 then raise exception 'OP_PAYMENT_PATCH';end if;
 method:=patch->>'payment';channel:=(patch->>'provider_pay_channel')::bigint;
 amount:=(patch->>'amount_to_collect')::numeric;
 if amount<0 or amount>10000000000 or amount<>round(amount,2) then raise exception 'OP_PAYMENT_AMOUNT';end if;
 perform pg_advisory_xact_lock(hashtextextended('99food-production:'||s::text||':'||oid,0));
 select * into f from pitacco_private.marketplace_99food_operational_finance_v2 where connection_id=p_connection and store_id=s and provider_order_id=oid for update;
 if not found or f.request_id is distinct from req or f.event_digest is distinct from dg then raise exception 'OP_PAYMENT_JOURNAL';end if;
 select * into strict o from public.orders where id=f.order_id for update;
 if o.store_id is distinct from s or o.request_id is distinct from req or o.source is distinct from '99food'
 or o.receipt->>'external_order_id' is distinct from oid or o.receipt->>'environment' is distinct from 'production'
 or o.receipt->>'marketplace_connection_id' is distinct from p_connection::text
 or not pitacco_private.marketplace_99food_persisted_scope_v2(o.id,s)
 or not exists(select 1 from pitacco_private.food99_production_admissions a where a.order_id=o.id and a.store_id=s
 and a.request_id=req and a.event_digest=dg and a.provider_order_id=oid)
 then raise exception 'OP_PAYMENT_IDENTITY';end if;
 if f.operational_payment_patch is not null then
  if f.operational_payment_patch is distinct from patch then raise exception 'OP_PAYMENT_ALREADY_VERIFIED_CONFLICT';end if;
  return jsonb_build_object('status','duplicate');
 end if;
 if f.state<>'unreconciled' or o.gross is not null or o.fees is not null
 or o.status not in ('pending','accepted')
 or (o.preparation_status='completed' and not (o.status='accepted' and o.receipt->>'logistics'='marketplace' and ps=600))
 or (ps=600 and not (o.status='accepted' and o.preparation_status='completed' and o.receipt->>'logistics'='marketplace'))
 or o.receipt->'provider_status' is distinct from to_jsonb(ps)
 or o.receipt->>'provider_finance_state' is distinct from 'unreconciled'
 then raise exception 'OP_PAYMENT_LOCAL_STATE';end if;
 if patch->'payment_online'='true'::jsonb then
  if not coalesce(method in ('PIX','ONLINE') and patch->>'payment_status'='paid'
   and amount=0 and patch->'collect_on_delivery'='false'::jsonb
   and patch->'payment_on_delivery'='false'::jsonb and patch->'provider_platform_payment_on_delivery'='false'::jsonb
   and not (patch ? 'change_for') and not (patch ? 'provider_platform_store_collection'),false)
  then raise exception 'OP_PAYMENT_ONLINE';end if;
 elsif channel not in (153,154,262,263,264) or method is distinct from (case when channel=153 then 'CASH' else 'card_on_delivery' end)
 or patch->>'payment_status' is distinct from 'pending'
 then raise exception 'OP_PAYMENT_OFFLINE';
 elsif o.receipt->>'logistics'='loja' then
  if amount<=0 or patch->'collect_on_delivery' is distinct from 'true'::jsonb
  or patch->'payment_on_delivery' is distinct from 'true'::jsonb or patch->'provider_platform_payment_on_delivery' is distinct from 'false'::jsonb
  or patch ? 'provider_platform_store_collection' then raise exception 'OP_PAYMENT_OWN';end if;
  if patch ? 'change_for' then
   if jsonb_typeof(patch->'change_for') is distinct from 'number' or channel<>153 then raise exception 'OP_PAYMENT_CHANGE';end if;
   change:=(patch->>'change_for')::numeric;
   if change<amount or change>10000000000 or change<>round(change,2) then raise exception 'OP_PAYMENT_CHANGE';end if;
  end if;
 elsif o.receipt->>'logistics'='marketplace' then
  if amount<>0 or patch->'collect_on_delivery' is distinct from 'false'::jsonb
  or patch->'payment_on_delivery' is distinct from 'false'::jsonb or patch->'provider_platform_payment_on_delivery' is distinct from 'true'::jsonb
  or jsonb_typeof(patch->'provider_platform_store_collection') is distinct from 'number'
  or (patch->>'provider_platform_store_collection')::numeric<=0 or patch ? 'change_for'
  then raise exception 'OP_PAYMENT_PLATFORM';end if;
 else raise exception 'OP_PAYMENT_MODE';end if;
 if coalesce(o.receipt->>'logistics','') not in ('loja','marketplace') then raise exception 'OP_PAYMENT_MODE';end if;
 r:=(o.receipt-keys)||patch;
 update pitacco_private.marketplace_99food_operational_finance_v2
 set operational_payment_patch=patch,operational_payment_verified_at=clock_timestamp() where order_id=o.id;
 update public.orders set receipt=r where id=o.id returning * into saved;
 if saved.receipt is distinct from r or saved.gross is not null or saved.fees is not null
 or saved.status is distinct from o.status or saved.preparation_status is distinct from o.preparation_status
 or saved.created_at is distinct from o.created_at or saved.accepted_at is distinct from o.accepted_at
 then raise exception 'OP_PAYMENT_OPERATION_CHANGED';end if;
 insert into public.operation_audit(store_id,order_id,action,details)
 values(s,o.id,'99food_operational_payment_verified',jsonb_build_object('accounting_authorized',false));
 return jsonb_build_object('status','verified');
end $function$
;
revoke all on function pitacco_private.marketplace_99food_verify_operational_payment_v2(uuid,uuid,jsonb) from public,anon,authenticated,service_role;
create function pitacco_private.marketplace_99food_finalize_completed_finance_v2(p_connection uuid,p_store uuid,p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare
 s constant uuid:=p_store;
 f pitacco_private.marketplace_99food_operational_finance_v2%rowtype;
 o public.orders%rowtype; saved public.orders%rowtype;
 oid text; req uuid; dg text; ep bigint; k text;
 sub bigint; disc bigint; dd bigint; freight bigint; service bigint; sf bigint; total bigint; base bigint; g bigint;
 r jsonb; patch jsonb;
begin
 if jsonb_typeof(p) is distinct from 'object' or p->>'store_id' is distinct from s::text
 or p->'provider_status' is distinct from '600'::jsonb or p->'database_write_allowed' is distinct from 'false'::jsonb
 or p->'merchant_settlement_cents' is distinct from 'null'::jsonb
 or coalesce(p->>'provider_order_id','')!~'^[1-9][0-9]{0,18}$'
 or coalesce(p->>'event_digest','')!~'^[a-f0-9]{64}$'
 or coalesce(p->>'observed_epoch','')!~'^[0-9]{10}$'
 then raise exception 'FINAL_FINANCE_SCOPE';end if;
 oid:=p->>'provider_order_id';req:=(p->>'request_id')::uuid;dg:=p->>'event_digest';ep:=(p->>'observed_epoch')::bigint;
 if req is null or ep not between extract(epoch from clock_timestamp())-60 and extract(epoch from clock_timestamp())+5
 then raise exception 'FINAL_FINANCE_FRESHNESS';end if;
 foreach k in array array['subtotal_cents','discount_cents','delivery_discount_cents','base_cents','gross_cents'] loop
  if jsonb_typeof(p->k) is distinct from 'number' or coalesce(p->>k,'')!~'^[0-9]{1,13}$' or (p->>k)::numeric>1000000000000
  then raise exception 'FINAL_FINANCE_AMOUNT';end if;
 end loop;
 foreach k in array array['freight_cents','service_cents','store_freight_cents','customer_total_cents'] loop
  if p->k is distinct from 'null'::jsonb and (jsonb_typeof(p->k) is distinct from 'number'
    or coalesce(p->>k,'')!~'^[0-9]{1,13}$' or (p->>k)::numeric>1000000000000)
  then raise exception 'FINAL_FINANCE_AMOUNT';end if;
 end loop;
 sub:=(p->>'subtotal_cents')::bigint;disc:=(p->>'discount_cents')::bigint;dd:=(p->>'delivery_discount_cents')::bigint;
 freight:=(p->>'freight_cents')::bigint;service:=(p->>'service_cents')::bigint;sf:=(p->>'store_freight_cents')::bigint;total:=(p->>'customer_total_cents')::bigint;
 if sub<=0 or disc>sub then raise exception 'FINAL_FINANCE_PRODUCT';end if;
 perform pg_advisory_xact_lock(hashtextextended('99food-production:'||s::text||':'||oid,0));
 select * into f from pitacco_private.marketplace_99food_operational_finance_v2 where connection_id=p_connection and store_id=s and provider_order_id=oid for update;
 if not found or f.request_id is distinct from req or f.event_digest is distinct from dg then raise exception 'FINAL_FINANCE_JOURNAL';end if;
 select * into strict o from public.orders where id=f.order_id for update;
 if o.store_id is distinct from s or o.request_id is distinct from req or o.source is distinct from '99food'
 or o.status is distinct from 'accepted' or o.preparation_status is distinct from 'completed'
 or o.receipt->>'environment' is distinct from 'production'
 or o.receipt->>'marketplace_connection_id' is distinct from p_connection::text
 or not pitacco_private.marketplace_99food_persisted_scope_v2(o.id,s)
 or o.receipt->>'external_order_id' is distinct from oid or o.receipt->'provider_status' is distinct from '600'::jsonb
 or o.receipt->'provider_operational_payment_verified' is distinct from 'true'::jsonb
 or o.receipt->>'logistics' is distinct from p->>'mode'
 or not exists(select 1 from pitacco_private.food99_production_admissions a where a.order_id=o.id and a.store_id=s and a.request_id=req and a.event_digest=dg and a.provider_order_id=oid)
 then raise exception 'FINAL_FINANCE_COMPLETION';end if;
 patch:=jsonb_build_object('subtotal',round(sub::numeric/100,2),'discount',round(disc::numeric/100,2),
 'delivery_fee_discount',round(dd::numeric/100,2),'delivery_fee_customer',round(freight::numeric/100,2),
 'provider_service_fee',round(service::numeric/100,2),'provider_store_charged_delivery',round(sf::numeric/100,2),
 'total',round(total::numeric/100,2),'provider_settlement_unverified',true);
 if p->>'mode'='loja' then
  if total is null or freight is null or service is null or total<>sub-disc+freight+service
  then raise exception 'FINAL_FINANCE_OWN_TOTAL';end if;
  if o.receipt->'payment_online'='false'::jsonb and (
   o.receipt#>'{courier_collection,received}' is distinct from 'true'::jsonb
   or jsonb_typeof(o.receipt->'amount_to_collect') is distinct from 'number'
   or (o.receipt->>'amount_to_collect')::numeric*100 is distinct from total)
  then raise exception 'FINAL_FINANCE_COLLECTION';end if;
  if not coalesce(o.receipt->'payment_online'='false'::jsonb or
   (o.receipt->'payment_online'='true'::jsonb and o.receipt->>'payment_status'='paid'),false)
  then raise exception 'FINAL_FINANCE_PAYMENT';end if;
  base:=sub-disc;g:=total;
 elsif p->>'mode'='marketplace' then
  if sf is null then raise exception 'FINAL_FINANCE_NATIVE_FREIGHT';end if;
  base:=greatest(0,sub-disc-dd-sf);g:=base;
  patch:=patch||jsonb_build_object('provider_product_net',round((sub-disc)::numeric/100,2),
   'provider_gross_basis','product_net_after_customer_discount','provider_merchant_rule_basis',round(base::numeric/100,2),
   'provider_merchant_rule_basis_kind','products_minus_item_and_delivery_discounts_minus_store_freight',
   'provider_customer_total',round(total::numeric/100,2),'provider_customer_total_unknown',total is null);
 else raise exception 'FINAL_FINANCE_MODE';end if;
 if base is distinct from (p->>'base_cents')::bigint or g is distinct from (p->>'gross_cents')::bigint
 then raise exception 'FINAL_FINANCE_BASE_CONFLICT';end if;
 if f.state='verified' then
  if f.reconciliation_patch is distinct from patch then raise exception 'FINAL_FINANCE_ALREADY_VERIFIED_CONFLICT';end if;
  return jsonb_build_object('status','duplicate');
 end if;
 if f.state<>'unreconciled' or o.gross is not null or o.fees is not null or o.receipt->>'provider_finance_state' is distinct from 'unreconciled'
 then raise exception 'FINAL_FINANCE_LOCAL_STATE';end if;
 r:=o.receipt||patch||jsonb_build_object('provider_finance_state','verified');
 if pitacco_private.commission_product_base_by_source('99food',r) is distinct from base
 or (p->>'mode'='marketplace' and pitacco_private.food99_native_financial_basis(r) is distinct from base)
 then raise exception 'FINAL_FINANCE_LEGACY_BASIS';end if;
 update pitacco_private.marketplace_99food_operational_finance_v2 set state='verified',reconciled_at=clock_timestamp(),reconciliation_patch=patch where order_id=o.id;
 update public.orders set gross=round(g::numeric/100,2),fees=0,receipt=r where id=o.id returning * into saved;
 if saved.status is distinct from o.status or saved.preparation_status is distinct from o.preparation_status
 or saved.created_at is distinct from o.created_at or saved.accepted_at is distinct from o.accepted_at
 or saved.receipt is distinct from r or saved.gross is distinct from round(g::numeric/100,2) or saved.fees is distinct from 0::numeric
 then raise exception 'FINAL_FINANCE_OPERATION_CHANGED';end if;
 insert into public.operation_audit(store_id,order_id,action,details)
 values(s,o.id,'99food_completed_financial_reconciled',jsonb_build_object('base_cents',base,'settlement_verified',false));
 return jsonb_build_object('status','verified');
end $function$
;
revoke all on function pitacco_private.marketplace_99food_finalize_completed_finance_v2(uuid,uuid,jsonb) from public,anon,authenticated,service_role;

create function pitacco_private.marketplace_99food_native_completion_eligible_v2(p_order uuid,p_store uuid,p_request uuid,p_receipt jsonb)
returns boolean language sql stable security invoker set search_path='' as $native_finance$
 select coalesce((p_receipt->>'provider_finance_state' is distinct from 'unreconciled' and pitacco_private.food99_native_financial_basis(p_receipt) is not null)
 or (p_receipt->>'provider_finance_state'='unreconciled' and p_receipt->>'logistics'='marketplace'
 and p_receipt->'provider_operational_verified'='true'::jsonb and exists(select 1 from pitacco_private.marketplace_99food_operational_finance_v2 f
 join public.orders o on o.id=f.order_id and o.store_id=f.store_id and o.request_id=f.request_id
 join pitacco_private.food99_production_admissions a on a.order_id=f.order_id and a.store_id=f.store_id and a.request_id=f.request_id and a.provider_order_id=f.provider_order_id and a.event_digest=f.event_digest
 where f.order_id=p_order and f.store_id=p_store and f.request_id=p_request and f.provider_order_id=p_receipt->>'external_order_id'
 and f.connection_id::text=p_receipt->>'marketplace_connection_id' and f.state='unreconciled'
 and o.gross is null and o.fees is null and o.receipt is not distinct from p_receipt
 and pitacco_private.marketplace_99food_persisted_scope_v2(o.id,o.store_id))),false)
$native_finance$;
revoke all on function pitacco_private.marketplace_99food_native_completion_eligible_v2(uuid,uuid,uuid,jsonb) from public,anon,authenticated,service_role;
create or replace function pitacco_private.marketplace_99food_complete_native_v2(
 p_connection uuid,p_store uuid,p_external text,p_request uuid,p_event bigint,p_observed bigint
) returns text language plpgsql security invoker set search_path='' as $complete$
declare s uuid:=p_store;
 o public.orders%rowtype; cutoff timestamptz;
begin
 if p_external is null or p_external!~'^[1-9][0-9]{0,18}$' or p_request is null
 or p_event is null or p_event<=0 or p_event>extract(epoch from clock_timestamp())+30
 or p_observed is null or p_observed not between extract(epoch from clock_timestamp())-30 and extract(epoch from clock_timestamp())+5
 then return 'review';end if;
 select rt.cutover_at into cutoff from pitacco_private.marketplace_99food_runtime_v2 rt
 where rt.connection_id=p_connection and pitacco_private.marketplace_99food_partner_enabled_v2(p_connection,s) for share;
 if not found then return 'disabled';end if;
 if p_event<extract(epoch from cutoff) then return 'review';end if;
 select p.* into o from public.orders p join pitacco_private.food99_production_admissions a
 on a.order_id=p.id and a.store_id=p.store_id and a.request_id=p.request_id
 where a.store_id=s and a.provider_order_id=p_external and a.request_id=p_request
 and p.source='99food' and p.created_at>=cutoff and p.receipt->>'external_order_id'=p_external
 and pitacco_private.marketplace_99food_resolve_order_v2(p.id,p.store_id)->>'connection_id'=p_connection::text
 and pitacco_private.marketplace_99food_native_completion_eligible_v2(p.id,p.store_id,p.request_id,p.receipt) for update of p;
 if not found then return 'not_admitted';end if;
 if o.status='accepted' and o.preparation_status='completed' and o.receipt->'provider_status'='600'::jsonb
 then return 'duplicate';end if;
 if o.status not in ('pending','accepted') or o.preparation_status='completed'
 or o.receipt->'provider_status' not in ('100'::jsonb,'200'::jsonb,'400'::jsonb,'500'::jsonb)
 or exists(select 1 from public.deliveries d where d.order_id=o.id)
 or exists(select 1 from pitacco_private.food99_production_actions j where j.order_id=o.id and j.action='cancel' and j.state in ('reserved','acknowledged'))
 then return 'review';end if;
 update public.orders set status='accepted',preparation_status='completed',
 accepted_at=coalesce(accepted_at,clock_timestamp()),
 receipt=receipt||jsonb_build_object('provider_status',600,'provider_native_completion_confirmed_at',clock_timestamp())
 where id=o.id;
 update pitacco_private.food99_production_actions set state='review',provider_status=600
 where order_id=o.id and state='queued';
 insert into public.operation_audit(store_id,order_id,action,details)
 values(s,o.id,'99food_production_native_completed',jsonb_build_object('provider_status',600,'official_observed_epoch',p_observed));
 return 'advance';
end $complete$;
create or replace function pitacco_private.marketplace_99food_reconcile_native_accept_v2(
 p_connection uuid,p_store uuid,p_external text,p_request uuid,p_status integer,p_observed bigint
) returns text language plpgsql security invoker set search_path='' as $native_accept$
declare o public.orders%rowtype;
begin
 if p_external is null or p_external!~'^[1-9][0-9]{0,18}$' or p_request is null
 or p_status is null or p_status not in (200,400,500)
 or p_observed is null or p_observed not between extract(epoch from clock_timestamp())-30 and extract(epoch from clock_timestamp())+5
 then return 'review';end if;
 select p.* into o from public.orders p
 join pitacco_private.food99_production_admissions a on a.order_id=p.id and a.store_id=p.store_id and a.request_id=p.request_id
 join pitacco_private.marketplace_99food_runtime_v2 rt on rt.connection_id=p_connection and p.created_at>=rt.cutover_at
 where p.store_id=p_store and p.source='99food' and a.provider_order_id=p_external and p.request_id=p_request
 and p.receipt->>'external_order_id'=p_external and p.receipt->>'environment'='production'
 and p.receipt->>'logistics'='marketplace' and p.receipt->'is_test'='false'::jsonb
 and p.receipt->'test'='false'::jsonb and p.receipt->'provider_sandbox'='false'::jsonb
 and pitacco_private.marketplace_99food_partner_enabled_v2(p_connection,p_store)
 and pitacco_private.marketplace_99food_resolve_order_v2(p.id,p.store_id)->>'connection_id'=p_connection::text
 and pitacco_private.marketplace_99food_native_completion_eligible_v2(p.id,p.store_id,p.request_id,p.receipt) for update of p;
 if not found then return 'not_admitted';end if;
 if o.status='accepted' and o.receipt->'provider_status'=to_jsonb(p_status) then return 'duplicate';end if;
 if o.status is distinct from 'pending' or o.preparation_status is distinct from 'preparing'
 or o.receipt->'provider_status' is distinct from '100'::jsonb
 or exists(select 1 from public.deliveries d where d.order_id=o.id)
 or exists(select 1 from pitacco_private.food99_production_actions j where j.order_id=o.id
 and (j.state in ('reserved','acknowledged','uncertain') or j.action<>'confirm'))
 then return 'review';end if;
 update public.orders set status='accepted',
 preparation_status=case when p_status=200 then 'preparing' else 'ready' end,
 accepted_at=coalesce(accepted_at,clock_timestamp()),
 receipt=receipt||jsonb_build_object('provider_status',p_status,
 'provider_accept_confirmed_at',clock_timestamp(),
 'provider_external_accept_reconciled',true,
 'provider_recovered_accepted',p_status=200 and o.created_at>=clock_timestamp()-interval '5 minutes')
 where id=o.id;
 update pitacco_private.food99_production_actions set state='review',provider_status=p_status
 where order_id=o.id and action='confirm' and state='queued';
 insert into public.operation_audit(store_id,order_id,action,details)
 values(p_store,o.id,'99food_production_external_accept_reconciled',jsonb_build_object('provider_status',p_status,'official_observed_epoch',p_observed,'provider_post_sent',false));
 return 'advance';
end $native_accept$;
create or replace function pitacco_private.marketplace_99food_record_partner_v2(
 p_connection uuid,p_store uuid,p_external text,p_request uuid,p_event bigint,p_delivery integer,p_status integer,p_observed bigint
) returns text language plpgsql security invoker set search_path='' as $partner$
declare s uuid:=p_store;
 oid uuid; previous pitacco_private.food99_production_partner_status%rowtype;
 next_state text; terminal boolean; was_terminal boolean; cutoff timestamptz;
begin
 if p_external is null or p_external!~'^[1-9][0-9]{0,18}$' or p_request is null
 or p_event is null or p_event<=0 or p_event>extract(epoch from clock_timestamp())+30
 or p_observed is null or p_observed not between extract(epoch from clock_timestamp())-30 and extract(epoch from clock_timestamp())+5
 or p_delivery is null or p_delivery not in (120,130,140,150,160,170,180,190)
 or p_status is null or p_status not in (100,200,400,500,600,901,902,903,921,922,923,941,942,943,944,945,946,961,971,981)
 then return 'review';end if;
 select rt.cutover_at into cutoff from pitacco_private.marketplace_99food_runtime_v2 rt
 where rt.connection_id=p_connection and pitacco_private.marketplace_99food_partner_enabled_v2(p_connection,s) for share;
 if not found then return 'disabled';end if;
 if p_event<extract(epoch from cutoff) then return 'review';end if;
 select o.id into oid from public.orders o join pitacco_private.food99_production_admissions a
 on a.order_id=o.id and a.store_id=o.store_id and a.request_id=o.request_id
 where a.store_id=s and a.provider_order_id=p_external and a.request_id=p_request
 and o.source='99food' and o.created_at>=cutoff
 and o.receipt->>'external_order_id'=p_external and o.receipt->>'environment'='production'
 and o.receipt->>'logistics'='marketplace' and o.receipt->'is_test'='false'::jsonb
 and o.receipt->'test'='false'::jsonb and o.receipt->'provider_sandbox'='false'::jsonb
 and pitacco_private.marketplace_99food_resolve_order_v2(o.id,o.store_id)->>'connection_id'=p_connection::text for update of o;
 if not found then return 'not_admitted';end if;
 if p_status in (200,400,500) then
  perform pitacco_private.marketplace_99food_reconcile_native_accept_v2(p_connection,s,p_external,p_request,p_status,p_observed);
 end if;
 if p_status=600 and exists(select 1 from public.orders where id=oid and pitacco_private.marketplace_99food_native_completion_eligible_v2(id,store_id,request_id,receipt)) then
  if pitacco_private.marketplace_99food_complete_native_v2(p_connection,s,p_external,p_request,p_event,p_observed) not in ('advance','duplicate') then
   return 'review';end if;
 end if;
 terminal:=p_status not in (100,200,400,500);
 next_state:=case when p_status=600 then 'delivered' when terminal then 'attention'
 else case p_delivery when 120 then 'courier_on_way' when 130 then 'courier_arrived'
 when 140 then 'in_delivery' when 150 then 'customer_arrived' when 160 then 'checking'
 when 180 then 'reassigning' else 'attention' end end;
 select * into previous from pitacco_private.food99_production_partner_status where order_id=oid;
 if found then
  was_terminal:=previous.provider_order_status not in (100,200,400,500);
  if was_terminal then
   if previous.provider_order_status=p_status then return 'duplicate';end if;
   return 'review';
  end if;
  if terminal then p_event:=greatest(p_event,previous.provider_timestamp);
  elsif p_event<previous.provider_timestamp then return 'stale';
  elsif p_event=previous.provider_timestamp then
   if previous.provider_order_status=p_status and previous.provider_delivery_status=p_delivery then return 'duplicate';end if;
   return 'review';
  end if;
 end if;
 insert into pitacco_private.food99_production_partner_status(order_id,provider_timestamp,provider_delivery_status,provider_order_status,state)
 values(oid,p_event,p_delivery,p_status,next_state)
 on conflict(order_id) do update set provider_timestamp=excluded.provider_timestamp,
 provider_delivery_status=excluded.provider_delivery_status,provider_order_status=excluded.provider_order_status,
 state=excluded.state,observed_at=clock_timestamp();
 return 'advance';
end $partner$;

-- Keep the deployed payment semantics; secondary accounts require the exact persisted evidence.

-- Source: schema_candidate_operational_finance.sql lines 699-735
create function pitacco_private.marketplace_99food_claim_finance_v2(p_connection uuid,p_store uuid,p_lane text)
returns jsonb language plpgsql security invoker set search_path='' as $claim_finance$
declare f pitacco_private.marketplace_99food_operational_finance_v2%rowtype;
begin
 if p_lane not in ('payment','reconciliation') then raise exception 'FINANCE_LANE';end if;
 if not pitacco_private.marketplace_99food_admission_ready_v2(p_connection,p_store) then return jsonb_build_object('status','disabled');end if;
 select q.* into f from pitacco_private.marketplace_99food_operational_finance_v2 q
 join public.orders o on o.id=q.order_id and o.store_id=q.store_id and o.request_id=q.request_id
 join pitacco_private.food99_production_admissions a on a.order_id=q.order_id and a.store_id=q.store_id
 and a.request_id=q.request_id and a.provider_order_id=q.provider_order_id and a.event_digest=q.event_digest
 where q.connection_id=p_connection and q.store_id=p_store and q.state='unreconciled'
 and pitacco_private.marketplace_99food_resolve_order_v2(o.id,o.store_id)->>'connection_id'=p_connection::text
 and o.gross is null and o.fees is null and o.receipt->>'provider_finance_state'='unreconciled'
 and (
 (p_lane='payment' and q.operational_payment_patch is null and q.next_payment_at<=clock_timestamp()
  and o.receipt->>'logistics' in ('loja','marketplace')
  and ((o.status in ('pending','accepted') and o.preparation_status<>'completed'
   and o.receipt->'provider_status' in ('100'::jsonb,'200'::jsonb,'400'::jsonb,'500'::jsonb))
   or (o.status='accepted' and o.preparation_status='completed' and o.receipt->>'logistics'='marketplace' and o.receipt->'provider_status'='600'::jsonb)))
 or (p_lane='reconciliation' and q.operational_payment_patch is not null and q.next_reconcile_at<=clock_timestamp()
  and o.status='accepted' and o.preparation_status='completed' and o.receipt->'provider_status'='600'::jsonb
  and o.receipt->'provider_operational_payment_verified'='true'::jsonb))
 order by case when p_lane='payment' then q.next_payment_at else q.next_reconcile_at end,q.created_at,q.order_id
 limit 1 for update of q skip locked;
 if not found then return jsonb_build_object('status','empty');end if;
 if p_lane='payment' then
  update pitacco_private.marketplace_99food_operational_finance_v2 set payment_attempts=payment_attempts+1,
   next_payment_at=clock_timestamp()+make_interval(secs=>15*power(2,least(payment_attempts,4))::integer) where order_id=f.order_id;
 else
  update pitacco_private.marketplace_99food_operational_finance_v2 set reconcile_attempts=reconcile_attempts+1,
   next_reconcile_at=clock_timestamp()+make_interval(secs=>60*power(2,least(reconcile_attempts,3))::integer) where order_id=f.order_id;
 end if;
 return jsonb_build_object('status','claimed','admission',jsonb_build_object(
 'connection_id',f.connection_id,'store_id',f.store_id,'provider_order_id',f.provider_order_id,'request_id',f.request_id,'event_digest',f.event_digest));
end $claim_finance$;
revoke all on function pitacco_private.marketplace_99food_claim_finance_v2(uuid,uuid,text) from public,anon,authenticated,service_role;


-- Enforced hold: operational admission is standard on future authorized
-- connections but cannot run before all shared guards/workers are installed.
ALTER TABLE pitacco_private.marketplace_intake_rollout_v2
 ADD CONSTRAINT multilojas_stage2_hold CHECK (NOT enabled);
ALTER TABLE pitacco_private.marketplace_99food_scope_v2
 ADD CONSTRAINT multilojas_stage2_hold CHECK (NOT enabled);
ALTER TABLE pitacco_private.marketplace_99food_runtime_v2
 ADD CONSTRAINT multilojas_stage2_hold CHECK
 (NOT admission_enabled AND NOT native_enabled AND NOT actions_enabled
 AND NOT print_enabled AND NOT delivery_enabled AND NOT partner_enabled AND NOT own_logistics_enabled);
DO $post$
DECLARE f record; tbl text; role_name text;
BEGIN
 IF EXISTS(SELECT 1 FROM pg_temp.ml_stage2_functions_before b LEFT JOIN pg_proc p ON p.oid=b.oid
 WHERE p.oid IS NULL OR md5(pg_get_functiondef(p.oid)) IS DISTINCT FROM b.body
 OR p.proowner IS DISTINCT FROM b.proowner OR p.proacl IS DISTINCT FROM b.proacl)
 THEN RAISE EXCEPTION 'LEGACY_FUNCTION_CHANGED'; END IF;
 IF EXISTS(SELECT 1 FROM pg_temp.ml_stage2_triggers_before b LEFT JOIN pg_trigger t ON t.oid=b.oid
 WHERE t.oid IS NULL OR md5(pg_get_triggerdef(t.oid)) IS DISTINCT FROM b.body OR t.tgenabled IS DISTINCT FROM b.tgenabled)
 THEN RAISE EXCEPTION 'LEGACY_TRIGGER_CHANGED'; END IF;
 IF EXISTS(SELECT 1 FROM pg_trigger t JOIN pg_class c ON c.oid=t.tgrelid JOIN pg_namespace n ON n.oid=c.relnamespace
 WHERE n.nspname IN ('public','storage','pitacco_private') AND NOT t.tgisinternal
 AND NOT EXISTS(SELECT 1 FROM pg_temp.ml_stage2_triggers_before b WHERE b.oid=t.oid))
 THEN RAISE EXCEPTION 'UNEXPECTED_NEW_TRIGGER'; END IF;
 FOR f IN SELECT p.oid,p.proname FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
 WHERE n.nspname IN ('public','pitacco_private','storage') AND p.prokind IN ('f','p')
 AND NOT EXISTS(SELECT 1 FROM pg_temp.ml_stage2_functions_before b WHERE b.oid=p.oid)
 LOOP
  FOREACH role_name IN ARRAY ARRAY['anon','authenticated','service_role'] LOOP
   IF has_function_privilege(role_name,f.oid,'EXECUTE') THEN
    RAISE EXCEPTION 'PREMATURE_RPC_GRANT: % %',role_name,f.proname; END IF;
  END LOOP;
 END LOOP;
 FOREACH tbl IN ARRAY ARRAY['marketplace_99food_runtime_v2','marketplace_99food_operational_finance_v2'] LOOP
  IF NOT EXISTS(SELECT 1 FROM pg_class WHERE oid=to_regclass('pitacco_private.'||tbl) AND relrowsecurity)
  THEN RAISE EXCEPTION 'RLS_MISSING: %',tbl; END IF;
  FOREACH role_name IN ARRAY ARRAY['anon','authenticated','service_role'] LOOP
   IF has_table_privilege(role_name,'pitacco_private.'||tbl,'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')
   THEN RAISE EXCEPTION 'UNEXPECTED_TABLE_PRIVILEGE: % %',role_name,tbl; END IF;
  END LOOP;
 END LOOP;
 IF EXISTS(SELECT 1 FROM pitacco_private.marketplace_connections_v2)
 OR EXISTS(SELECT 1 FROM pitacco_private.marketplace_intake_rollout_v2)
 OR EXISTS(SELECT 1 FROM pitacco_private.marketplace_99food_scope_v2)
 OR EXISTS(SELECT 1 FROM pitacco_private.marketplace_order_identity_v2)
 OR EXISTS(SELECT 1 FROM pitacco_private.marketplace_99food_runtime_v2)
 OR EXISTS(SELECT 1 FROM pitacco_private.marketplace_99food_operational_finance_v2)
 THEN RAISE EXCEPTION 'UNEXPECTED_ACTIVATION'; END IF;
END $post$;
SELECT 'MULTILOJAS_STAGE2_ROUTINES_INSTALLED_HELD' AS result;
