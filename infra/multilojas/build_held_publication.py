#!/usr/bin/env python3
"""Build a distinct held production migration from exact approved rehearsal bodies.

Never execute fixture SQL against the live DB. The migration is transaction-only,
requires an empty scoped registry and retains every hold and fingerprint check.
"""
import hashlib
import pathlib
import re
import sys

SOURCES=(
 ("stage3b_live_scope_rehearsal.sql","16d65e9a7aa5eb90879a431d3970fcf84964e99c","hold"),
 ("stage3b_live_admission_rehearsal.sql","b64ef9788f862bdaae81fd10a9d5c25d2dbcd35d","pre"),
 ("stage3b_live_finance_rehearsal.sql","77e6c8f5820a81e7421ac574efd6ad690a9423c4","pre"),
 ("stage3b_live_cancel_auto_rehearsal.sql","49fcf7cfd56a7dceda2b12b077b38cbe372b2b8f","pre"),
 ("stage3c_live_ifood_print_rehearsal.sql","960759cc9b2213c10981f65567454378efb0b986","pre"),
 ("stage3d_held_enrollment_rehearsal.sql","96dfc095feaf0d148b60bcae9a43aba5fb0927e1","pre")
)
GUARD="""
DO $held_publication_guard$
BEGIN
 IF (SELECT count(*) FROM pg_constraint WHERE conname='multilojas_stage2_hold' AND convalidated
 AND contype='c' AND conrelid IN (
 'pitacco_private.marketplace_intake_rollout_v2'::regclass,
 'pitacco_private.marketplace_99food_scope_v2'::regclass,
 'pitacco_private.marketplace_99food_runtime_v2'::regclass))<>3
 OR EXISTS(SELECT 1 FROM pitacco_private.marketplace_connections_v2)
 OR EXISTS(SELECT 1 FROM pitacco_private.marketplace_intake_rollout_v2)
 OR EXISTS(SELECT 1 FROM pitacco_private.marketplace_99food_scope_v2)
 OR EXISTS(SELECT 1 FROM pitacco_private.marketplace_99food_runtime_v2)
 OR EXISTS(SELECT 1 FROM pitacco_private.marketplace_order_identity_v2)
 OR EXISTS(SELECT 1 FROM pitacco_private.marketplace_99food_operational_finance_v2)
 OR pitacco_private.marketplace_99food_runtime_registry_v2() IS DISTINCT FROM '[]'::jsonb
 THEN RAISE EXCEPTION 'HELD_PUBLICATION_REQUIRES_EMPTY_SCOPED_REGISTRY'; END IF;
 IF (SELECT count(*) FROM pg_trigger t WHERE NOT tgisinternal AND tgenabled='O'
 AND ((tgrelid='public.orders'::regclass AND tgname='zz_marketplace_99food_operational_guard_v2'
 AND tgfoid='pitacco_private.marketplace_99food_operational_guard_v2()'::regprocedure)
 OR (tgrelid='public.deliveries'::regclass AND tgname='aaa_marketplace_99food_own_deadline_v2'
 AND tgfoid='pitacco_private.marketplace_99food_own_deadline_v2()'::regprocedure)
 OR (tgrelid='public.print_jobs'::regclass AND tgname='marketplace_print_snapshot_v2'
 AND tgfoid='pitacco_private.marketplace_print_snapshot_v2()'::regprocedure)))<>3
 THEN RAISE EXCEPTION 'STAGE3A_GUARDS_REQUIRED'; END IF;
END $held_publication_guard$;
"""
HEAD="""-- Held publication. No fixtures, no activation, no account registration.
SET LOCAL lock_timeout='3s';
SET LOCAL statement_timeout='60s';
SET LOCAL plpgsql.check_asserts=on;
SELECT pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('pitacco-multilojas-stage1',0));
"""
def build(directory):
    directory=pathlib.Path(directory)
    out=[HEAD,GUARD]
    for name,digest,tag in SOURCES:
        raw=(directory/name).read_bytes()
        actual=hashlib.sha1(b"blob "+str(len(raw)).encode()+b"\0"+raw).hexdigest()
        if actual!=digest:raise ValueError("source_fingerprint_changed: "+name)
        source=raw.decode()
        start=source.index("DO $"+tag+"$")
        end=source.index("END $"+tag+"$;",start)+len("END $"+tag+"$;")
        pre=source[start:end]
        # Only replace the clone-specific entry check. All reconciled function
        # definitions, local fingerprint checks and postconditions remain exact.
        if "pitacco.multilojas_rehearsal" not in pre:raise ValueError("unexpected_guard")
        out.append("\n-- Reconciled held component: "+name+"\n")
        out.append(GUARD)
        if name=="stage3b_live_admission_rehearsal.sql":
            out.append("DO $$ BEGIN IF to_regprocedure('pitacco_private.marketplace_99food_shared_action_gate_v2(uuid)') IS NULL THEN RAISE EXCEPTION 'SCOPE_REQUIRED'; END IF; END $$;")
        if name=="stage3b_live_finance_rehearsal.sql":
            out.append("DO $$ BEGIN IF to_regprocedure('pitacco_private.food99_operational_admit_common_v2(uuid,uuid,uuid,text,bigint,jsonb)') IS NULL THEN RAISE EXCEPTION 'ADMISSION_REQUIRED'; END IF; END $$;")
        if name=="stage3b_live_cancel_auto_rehearsal.sql":
            checks=pre[pre.index(" IF md5(pg_get_functiondef("):pre.rindex("END $pre$;")]
            out.append("DO $$ BEGIN IF to_regprocedure('pitacco_private.food99_finalize_finance_common_v2(uuid,uuid,jsonb)') IS NULL THEN RAISE EXCEPTION 'FINANCE_REQUIRED'; END IF;"+checks+"END $$;")
        body=source[end:]
        if name=="stage3d_held_enrollment_rehearsal.sql":
            body=body[:body.index("DO $fixture$")]
        out.append(body)
    out.extend([GUARD, """
DO $held_end$
BEGIN
 IF to_regprocedure('pitacco_private.marketplace_99food_prepare_held_v2(uuid,uuid,text,text,text,text)') IS NULL
 OR has_function_privilege('authenticated','pitacco_private.marketplace_99food_prepare_held_v2(uuid,uuid,text,text,text,text)','EXECUTE')
 OR has_function_privilege('service_role','pitacco_private.marketplace_99food_prepare_held_v2(uuid,uuid,text,text,text,text)','EXECUTE')
 THEN RAISE EXCEPTION 'HELD_PUBLICATION_POSTCONDITION'; END IF;
END $held_end$;
SELECT 'MULTILOJAS_SHARED_FUNCTIONS_INSTALLED_HELD' AS result;
"""])
    result="\n".join(out)
    if re.search(r"DROP\s+CONSTRAINT\s+multilojas_stage2_hold|DO\s+\$fixture\$|pitacco\.multilojas_rehearsal",result,re.I):
        raise ValueError("forbidden_production_statement")
    return result

if __name__=="__main__":
    sys.stdout.write(build(sys.argv[1]))
