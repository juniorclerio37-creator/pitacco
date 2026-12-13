#!/usr/bin/env bash
set -euo pipefail
umask 077
# Read-only diagnostics. No credentials, provider requests, migration,
# service restart, or changes to currently active order processing.
[[ $(id -u) == 0 ]]
cd /root/pitacco-migration/99food-release-1ElURc/pacote
echo INSTALLED_FILES
for path in scripts/99food-sandbox-{cycle.sh,cycle.mjs,worker.mjs} supabase/functions/_shared/99food-sandbox-{preparation-worker,preparation-adapter,action-executor,token-upkeep,transport}.mjs; do
 if [[ -f "$path" && ! -L "$path" ]]; then
  printf '%s ' "$path"; git hash-object "$path"
 else echo "MISSING $path"; fi
done
echo DATABASE_PREFLIGHT
docker exec -i supabase-db psql -X -qAt -U postgres -d postgres -v ON_ERROR_STOP=1 <<'SQL'
begin read only;
select jsonb_build_object(
 'audit_direct_insert_anon',has_table_privilege('anon','public.operation_audit','INSERT'),
 'audit_direct_insert_authenticated',has_table_privilege('authenticated','public.operation_audit','INSERT'),
 'audit_rls',(select relrowsecurity from pg_class where oid='public.operation_audit'::regclass),
 'departure_single',to_regprocedure('public.pitacco_driver_depart_single(uuid)') is not null,
 'departure_capture_installed',to_regclass('pitacco_private.food99_departure_intents') is not null,
 'arrival_probe_installed',to_regclass('pitacco_private.food99_arrival_probe_enrollment') is not null,
 'readiness_proof_installed',to_regclass('pitacco_private.food99_local_ready_proofs') is not null,
 'queued_preparation',(select count(*) from pitacco_private.food99_preparation_requests where state='queued'),
 'pending_preparation',(select count(*) from pitacco_private.food99_preparation_requests where state in ('claimed','review')),
 'pending_journal',(select count(*) from pitacco_private.food99_action_journal where state not in ('committed','invalid_code','superseded_cancelled')),
 'active_sandbox_orders',(select count(*) from public.orders where source='99food' and status in ('pending','accepted') and receipt->'provider_sandbox'='true'::jsonb),
 'private_function_hashes',(select jsonb_object_agg(p.proname||'('||pg_get_function_identity_arguments(p.oid)||')',md5(pg_get_functiondef(p.oid))) from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='pitacco_private' and p.proname in ('food99_guard_dispatch','food99_reserve_action','food99_claim_preparation','food99_record_action','food99_commit_preparation','food99_reserve_delivery_code_bound')),
 'audit_policy_commands',(select coalesce(jsonb_agg(jsonb_build_object('name',policyname,'cmd',cmd,'roles',roles)),'[]'::jsonb) from pg_policies where schemaname='public' and tablename='operation_audit')
);
rollback;
SQL
echo LOGISTICS_PREFLIGHT_READ_ONLY_OK
