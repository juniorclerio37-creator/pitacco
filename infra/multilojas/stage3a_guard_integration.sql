-- #409 Stage 3A: integrate scoped finance/print/deadline guards only.
-- Stage 2 hold constraints remain in place. No account authorization or activation.
-- Execute with psql -X -1 -v ON_ERROR_STOP=1, clone first.
SET LOCAL lock_timeout='3s';
SET LOCAL statement_timeout='60s';
SET LOCAL plpgsql.check_asserts=on;
SELECT pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('pitacco-multilojas-stage1',0));
DO $pre$
BEGIN
 IF (SELECT count(*) FROM pg_constraint WHERE conname='multilojas_stage2_hold' AND convalidated
 AND conrelid IN ('pitacco_private.marketplace_intake_rollout_v2'::regclass,
 'pitacco_private.marketplace_99food_scope_v2'::regclass,'pitacco_private.marketplace_99food_runtime_v2'::regclass))<>3
 OR EXISTS(SELECT 1 FROM pitacco_private.marketplace_connections_v2)
 OR EXISTS(SELECT 1 FROM pitacco_private.marketplace_intake_rollout_v2)
 OR EXISTS(SELECT 1 FROM pitacco_private.marketplace_99food_scope_v2)
 OR EXISTS(SELECT 1 FROM pitacco_private.marketplace_99food_runtime_v2)
 OR EXISTS(SELECT 1 FROM pitacco_private.marketplace_order_identity_v2)
 OR EXISTS(SELECT 1 FROM pitacco_private.marketplace_99food_operational_finance_v2)
 THEN RAISE EXCEPTION 'STAGE2_HOLD_REQUIRED_EMPTY_REGISTRY'; END IF;
 IF NOT EXISTS(SELECT 1 FROM pg_trigger WHERE tgrelid='public.orders'::regclass
 AND tgname='zz_food99_operational_finance_guard'
 AND tgfoid='pitacco_private.food99_operational_finance_guard()'::regprocedure
 AND tgtype=23 AND tgenabled='O' AND NOT tgisinternal)
 THEN RAISE EXCEPTION 'LEGACY_FINANCE_TRIGGER_CHANGED'; END IF;
END $pre$;
CREATE TEMP TABLE ml3_before ON COMMIT DROP AS
SELECT p.oid,pg_get_functiondef(p.oid) AS definition,p.proowner,p.proacl
FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
WHERE n.nspname IN ('public','pitacco_private','storage') AND p.prokind IN ('f','p');
CREATE TEMP TABLE ml3_triggers ON COMMIT DROP AS
SELECT t.oid,pg_get_triggerdef(t.oid) AS definition,t.tgenabled
FROM pg_trigger t JOIN pg_class c ON c.oid=t.tgrelid JOIN pg_namespace n ON n.oid=c.relnamespace
WHERE n.nspname IN ('public','pitacco_private','storage') AND NOT t.tgisinternal;

CREATE TRIGGER zz_marketplace_99food_operational_guard_v2 BEFORE INSERT OR UPDATE ON public.orders
 FOR EACH ROW EXECUTE FUNCTION pitacco_private.marketplace_99food_operational_guard_v2();
CREATE TRIGGER aaa_marketplace_99food_own_deadline_v2 BEFORE INSERT OR UPDATE ON public.deliveries
 FOR EACH ROW EXECUTE FUNCTION pitacco_private.marketplace_99food_own_deadline_v2();
CREATE TRIGGER marketplace_print_snapshot_v2 BEFORE INSERT ON public.print_jobs
 FOR EACH ROW EXECUTE FUNCTION pitacco_private.marketplace_print_snapshot_v2();

-- Patch the exact live routine, not a stale copy. Preserve every preexisting line.
DO $patch$
DECLARE
 original text; patched text;
 anchor constant text:=$anchor$ select * into f from pitacco_private.food99_operational_finance where order_id=new.id;$anchor$;
 addition constant text:=$addition$ -- Only a durable scoped ledger entry can delegate to the scoped guard.
 -- The independently installed scoped BEFORE trigger still validates every
 -- identity, payment and financial field; a receipt flag alone is insufficient.
 if exists(select 1 from pitacco_private.marketplace_99food_operational_finance_v2 q
  where q.order_id=new.id and q.store_id=new.store_id and q.request_id=new.request_id
  and q.connection_id::text=new.receipt->>'marketplace_connection_id'
  and q.provider_order_id=new.receipt->>'external_order_id') then
  if not exists(select 1 from pg_trigger t where t.tgrelid='public.orders'::regclass
   and t.tgname='zz_marketplace_99food_operational_guard_v2'
   and t.tgfoid='pitacco_private.marketplace_99food_operational_guard_v2()'::regprocedure
   and t.tgenabled in ('O','A') and not t.tgisinternal)
  then raise exception '99FOOD_SCOPED_GUARD_REQUIRED' using errcode='23514';end if;
  if exists(select 1 from pitacco_private.food99_operational_finance l where l.order_id=new.id)
  then raise exception '99FOOD_DOUBLE_LEDGER' using errcode='23514';end if;
  return new;
 end if;
$addition$;
BEGIN
 SELECT definition INTO STRICT original FROM pg_temp.ml3_before
 WHERE oid='pitacco_private.food99_operational_finance_guard()'::regprocedure;
 IF (length(original)-length(replace(original,anchor,'')))<>length(anchor)
 OR strpos(original,'99FOOD_SCOPED_GUARD_REQUIRED')<>0
 OR strpos(original,'pitacco_private.food99_operational_finance%rowtype')=0
 OR strpos(original,'99FOOD_UNAUTHORIZED_UNKNOWN_MONEY')=0
 THEN RAISE EXCEPTION 'LEGACY_FINANCE_BODY_REQUIRES_REVIEW'; END IF;
 EXECUTE replace(original,anchor,addition||anchor);
 SELECT pg_get_functiondef('pitacco_private.food99_operational_finance_guard()'::regprocedure) INTO patched;
 IF replace(patched,addition,'') IS DISTINCT FROM original
 THEN RAISE EXCEPTION 'LEGACY_FINANCE_BODY_NOT_PRESERVED'; END IF;
END $patch$;

DO $post$
BEGIN
 IF EXISTS(SELECT 1 FROM pg_temp.ml3_before b LEFT JOIN pg_proc p ON p.oid=b.oid
 WHERE p.oid IS NULL OR p.proowner IS DISTINCT FROM b.proowner OR p.proacl IS DISTINCT FROM b.proacl
 OR (b.oid<>'pitacco_private.food99_operational_finance_guard()'::regprocedure
 AND pg_get_functiondef(p.oid) IS DISTINCT FROM b.definition))
 THEN RAISE EXCEPTION 'UNEXPECTED_FUNCTION_CHANGE'; END IF;
 IF EXISTS(SELECT 1 FROM pg_temp.ml3_triggers b LEFT JOIN pg_trigger t ON t.oid=b.oid
 WHERE t.oid IS NULL OR pg_get_triggerdef(t.oid) IS DISTINCT FROM b.definition OR t.tgenabled IS DISTINCT FROM b.tgenabled)
 THEN RAISE EXCEPTION 'LEGACY_TRIGGER_CHANGED'; END IF;
 IF (SELECT count(*) FROM pg_trigger WHERE NOT tgisinternal AND tgenabled='O'
 AND ((tgrelid='public.orders'::regclass AND tgname='zz_marketplace_99food_operational_guard_v2'
 AND tgfoid='pitacco_private.marketplace_99food_operational_guard_v2()'::regprocedure)
 OR (tgrelid='public.deliveries'::regclass AND tgname='aaa_marketplace_99food_own_deadline_v2'
 AND tgfoid='pitacco_private.marketplace_99food_own_deadline_v2()'::regprocedure)
 OR (tgrelid='public.print_jobs'::regclass AND tgname='marketplace_print_snapshot_v2'
 AND tgfoid='pitacco_private.marketplace_print_snapshot_v2()'::regprocedure)))<>3
 THEN RAISE EXCEPTION 'SCOPED_TRIGGERS_NOT_READY'; END IF;
 IF pitacco_private.marketplace_99food_runtime_registry_v2() IS DISTINCT FROM '[]'::jsonb
 THEN RAISE EXCEPTION 'UNEXPECTED_ACTIVATION'; END IF;
END $post$;
SELECT 'MULTILOJAS_STAGE3A_GUARDS_INSTALLED_HELD' AS result;
