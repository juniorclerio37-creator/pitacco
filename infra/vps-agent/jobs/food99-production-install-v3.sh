#!/usr/bin/env bash
# Install reviewed 99Food production backend, ALL production gates remain OFF.
# No refresh, provider POST, real order change, merchant plan change or timer enable.
set +x
set -euo pipefail
umask 077
REF=520184ac05d2611df2c1d8fc6a740860beadca14
REPO=juniorclerio37-creator/pitacco
BASE=/opt/pitacco-99food-production/v2
ROOT=/root/pitacco-migration
[[ $(id -u) == 0 && -d "$BASE" && ! -L "$BASE" && $(stat -c '%u:%a' "$BASE") == 0:700 ]]
exec 9>"$ROOT/99food-production-stage.lock"
flock -n 9
for name in intake action; do
 for kind in service timer; do
  if systemctl is-active --quiet "pitacco-99food-production-$name.$kind"; then echo ACTIVE_PRODUCTION_WORKER_BLOCKED; exit 1; fi
 done
done
WORK=$(mktemp -d "$ROOT/.food99-install-v3-XXXXXX")
trap 'rm -rf -- "$WORK"' EXIT
mkdir -m 0700 "$WORK/new"
while read -r hash path; do
 case "$path" in infra/99food-production/*.py|docs/sql/99food-production-*.sql) ;; *) exit 1;; esac
 dest="$WORK/new/${path##*/}"
 gh api "repos/$REPO/contents/$path?ref=$REF" --jq '.content' | base64 -d > "$dest"
 [[ $(git hash-object "$dest") == "$hash" ]]
done <<'MANIFEST'
894c9e89add9bec63f7ffd235d24d137a154293d infra/99food-production/action_worker.py
4f25ef730d1db88e09d0398e73d4491200709f09 infra/99food-production/admission_worker.py
d9624d3b0e27e64cec0c599e61bf7dbcc85ec8a4 infra/99food-production/cache_current_token.py
d18174e080e20a6bf6bbae086d9166121d9cbd39 infra/99food-production/cancel_reconciliation.py
cea37a4ab74062e1e29725fa2e5343f97fcd942d infra/99food-production/database_adapter.py
5f2a9bdffb64b772f0919a8881abf04fae85beac infra/99food-production/event_codec.py
beabb768633195a8dfc3661efe3eb6a2bf6d0dd8 infra/99food-production/inbox.py
ec60505d90b12f3ff3927ac81bcf044339b1ee4a infra/99food-production/intake_worker.py
06fdb3fa6e2f16f33c227d582455864330f369a5 infra/99food-production/order_actions.py
c0a789b9593bfb6d208a454bee5aa76e3fa159e7 infra/99food-production/own_delivery_executor.py
5714bbd983a5d181b9316e28648e514108ab4160 infra/99food-production/own_delivery_plan.py
4788f99b4b14ad774c28a0fc04454ef77e7ad055 infra/99food-production/partner_logistics.py
9111bb0f9a5892daf95c0efd274e488c3ce4980f infra/99food-production/partner_reconciliation.py
4c2369725ff38e78046a7b9e5fd880152ae7b257 infra/99food-production/partner_snapshot.py
a7d5454e788e5886f2b2034328f65741278de2e7 infra/99food-production/pitacco_receipt.py
e4cb0f4c6d44af2b1da1a50134cbb6fd26e50117 infra/99food-production/plan_event.py
a2a1ce445760727c80f8a7367d72922401a2f70b infra/99food-production/project_order.py
47fd8b9100d63abe6c04a5dce44727b496624c64 infra/99food-production/provider_reader.py
6bf2594799a81f503f557ba1fecc43d193327b15 infra/99food-production/provider_writer.py
47537282b0b99a188d6c98c8286cb2df4e4bd11e infra/99food-production/receiver.py
92b0512e67b922dbdcf762becf6b2344505a1a9b infra/99food-production/receiver_service.py
9b9b64d1a1c82a8e47016353e642510f108a1a55 infra/99food-production/reconcile_cancel_event.py
96ace8bf24d3ca3a6a35ccaf5accca044b7e3fef infra/99food-production/test_action_worker.py
5b36ec6a51275e0aa0182b0edef3dcd11fa093f0 infra/99food-production/test_admission_worker.py
7e98137e8a68f25d62c0c697f78421e1a30a2157 infra/99food-production/test_cancel_queue.py
0feeb732a6fb312d2f34832abdc8bc32bceef55a infra/99food-production/test_database_adapter.py
bbad7b16e54741adeff341ad0a4d70d7bf223129 infra/99food-production/test_event_codec.py
ca9513f39519ecb2a001f0a1844cb009a983df5a infra/99food-production/test_inbox.py
9162a877f84f8a0c4ddf4c82e006c9e391cb4b4f infra/99food-production/test_intake_worker.py
d9ed75002348ec7be7b4cc17dcd223668662164d infra/99food-production/test_order_actions.py
70ba7a34e112e3b16762e50b35952f82fd1aa7bb infra/99food-production/test_own_delivery_executor.py
321b2f57565007a4fd8c86d756e6218efc0dd1df infra/99food-production/test_own_delivery_plan.py
b2b5419c65820a769f9110fc4a27d56c88e1536f infra/99food-production/test_partner_logistics.py
cc0d196c68b45fb859ab808462d153a3264277e6 infra/99food-production/test_partner_queue.py
d0036bbdc043f1b1c0353fc5afe368fa66e84a66 infra/99food-production/test_partner_reconciliation.py
c7ca7954b00fa69157da0ee74fda252605f94080 infra/99food-production/test_partner_snapshot.py
5be61d63937aa0307653c796dcb1d5a8c6eb7e84 infra/99food-production/test_pitacco_receipt.py
7accdb18ae817ccf4629d8c0c3c999c13cec4ef0 infra/99food-production/test_plan_event.py
4ff50801c770b15f9c6d81747e3de7dec5d70093 infra/99food-production/test_project_order.py
8e101c1c31cd01d3a85e86ccb71c0dcdb1574f04 infra/99food-production/test_provider_writer.py
0133cb5fd1360f8a83ab80b7da8253e094cb25ba infra/99food-production/test_receiver.py
1b740d786f33d438ba3d382ac72d1d5e310ed27e infra/99food-production/test_reconcile_cancel_event.py
4b0ddc2f88d76efcb0950c88081b94f5342e30c0 infra/99food-production/test_verify_event.py
4210265128542c8532c63e3426caf98b890ceb4c infra/99food-production/token_reader.py
991ceaa256c920ad90e51c19711f92f004423f2d infra/99food-production/verify_event.py
4df682f5ea95392df01cbddc8e16b15e2cb961c0 docs/sql/99food-production-actions.sql
6f15ab222ef8edf83787383008d80cf85adce2d9 docs/sql/99food-production-admission.sql
4e19bb0bd5e8f8687f4b9c1b26e5120f04c683ee docs/sql/99food-production-own-completion.sql
933727477fdf92d4b82eef5115d516d2b6034644 docs/sql/99food-production-own-journal.sql
a4a36c2508cc2f24c5ef6d75ad0fdce87e400914 docs/sql/99food-production-partner-status.sql
MANIFEST
(cd "$WORK/new"; PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s . -p 'test_*.py' -q)
# Require successful exact-commit full CI, not a prior green run.
gh api "repos/$REPO/actions/runs?head_sha=$REF&event=pull_request&per_page=100" > "$WORK/ci.json"
python3 - "$WORK/ci.json" <<'PY'
import json,sys
runs=json.load(open(sys.argv[1]))["workflow_runs"]
required={"99Food production verification","Pitacco — ensaio SQL com rollback integral","Validar site e cardápio","Pitacco Windows","Pitacco Control Center — validar e publicar"}
for name in sorted(required):
    matches=[r for r in runs if r["name"]==name]
    if not matches or max(matches,key=lambda r:r["id"]).get("conclusion")!="success":
        raise SystemExit("CI_NAO_APROVADO: "+name)
print("CI_REVISAO_EXATA_OK")
PY
# Existing receiver stays running and unchanged. Never touch its credentials.
for f in receiver.py receiver_service.py; do
 [[ -f "$BASE/$f" && ! -L "$BASE/$f" ]]
 cmp -s "$BASE/$f" "$WORK/new/$f" || { echo RECEPTOR_DIFERENTE_BLOQUEADO; exit 1; }
done
# Save the original backend and affected DB function definitions for review.
BACKUP=$(mktemp -d "$ROOT/99food-production-v3-backup-XXXXXX")
cp -a "$BASE/." "$BACKUP/"
docker exec supabase-db pg_dump -U postgres -d postgres --schema-only --schema=pitacco_private --no-owner --no-privileges > "$BACKUP/private-schema.sql"
{
 cat <<'SQL'
BEGIN;
SET LOCAL lock_timeout='2s';
SET LOCAL statement_timeout='45s';
DO $preflight$
BEGIN
 IF to_regclass('pitacco_private.food99_production_pilot') IS NULL
 OR to_regclass('pitacco_private.food99_production_admissions') IS NULL
 OR to_regclass('pitacco_private.food99_production_actions') IS NULL
 OR to_regclass('pitacco_private.own_delivery_returns') IS NULL
 OR to_regclass('pitacco_private.food99_manual_dispatch_permits') IS NULL
 OR to_regprocedure('pitacco_private.food99_guard_dispatch()') IS NULL
 OR to_regprocedure('pitacco_private.food99_require_delivery_proof()') IS NULL
 THEN RAISE EXCEPTION '99FOOD_DEPENDENCY_MISSING'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.stores WHERE id='8732707e-e0e4-47af-b930-3e7d2d9042b9')
 OR NOT EXISTS(SELECT 1 FROM pitacco_private.food99_production_pilot WHERE store_id='8732707e-e0e4-47af-b930-3e7d2d9042b9')
 OR EXISTS(SELECT 1 FROM pitacco_private.food99_production_pilot WHERE enabled OR actions_enabled OR print_enabled OR delivery_enabled)
 OR EXISTS(SELECT 1 FROM pitacco_private.food99_production_admissions)
 OR EXISTS(SELECT 1 FROM pitacco_private.food99_production_actions)
 THEN RAISE EXCEPTION '99FOOD_PRODUCTION_NOT_EMPTY_OR_DISABLED'; END IF;
 IF pitacco_private.control_store_order_gate('8732707e-e0e4-47af-b930-3e7d2d9042b9'::uuid)->>'orders_blocked' IS DISTINCT FROM 'false'
 OR pitacco_private.control_store_order_gate('8732707e-e0e4-47af-b930-3e7d2d9042b9'::uuid)->>'plan_access' IS DISTINCT FROM 'ready'
 THEN RAISE EXCEPTION '99FOOD_COMMERCIAL_GATE_REVIEW_NO_PLAN_CHANGE'; END IF;
END $preflight$;
SQL
 for f in 99food-production-admission.sql 99food-production-actions.sql 99food-production-partner-status.sql 99food-production-own-journal.sql 99food-production-own-completion.sql; do
  sed -e '/^begin;$/d' -e '/^commit;$/d' "$WORK/new/$f"
 done
 cat <<'SQL'
DO $checks$
BEGIN
 IF EXISTS(SELECT 1 FROM pitacco_private.food99_production_pilot WHERE enabled OR actions_enabled OR print_enabled OR delivery_enabled OR partner_status_enabled OR own_logistics_enabled)
 OR EXISTS(SELECT 1 FROM pitacco_private.food99_production_admissions)
 OR EXISTS(SELECT 1 FROM pitacco_private.food99_production_actions)
 OR EXISTS(SELECT 1 FROM pitacco_private.food99_production_own_journal)
 OR EXISTS(SELECT 1 FROM pitacco_private.food99_production_partner_status)
 OR has_table_privilege('authenticated','pitacco_private.food99_production_own_journal','INSERT')
 OR has_function_privilege('authenticated','pitacco_private.food99_prod_own_commit_code(uuid,uuid,uuid,integer,bigint)','EXECUTE')
 THEN RAISE EXCEPTION '99FOOD_POSTCHECK_FAILED'; END IF;
END $checks$;
NOTIFY pgrst,'reload schema';
COMMIT;
SQL
} > "$WORK/install.sql"
# Actual DB rehearsal first; same SQL, no real order changes.
sed 's/^COMMIT;$/ROLLBACK;/' "$WORK/install.sql" | docker exec -i supabase-db psql -X -w -q -U postgres -d postgres -v ON_ERROR_STOP=1
echo ENSAIO_REAL_COM_ROLLBACK_OK
docker exec -i supabase-db psql -X -w -q -U postgres -d postgres -v ON_ERROR_STOP=1 < "$WORK/install.sql"
# Receiver files remain identical; worker files are inactive and versioned by
# the backup. Rename each file atomically on the same filesystem.
for file in "$WORK/new/"*.py; do
 name="${file##*/}"
 case "$name" in receiver.py|receiver_service.py) continue;; esac
 install -o root -g root -m 0600 "$file" "$BASE/.$name.next"
 mv -f -- "$BASE/.$name.next" "$BASE/$name"
done
(cd "$BASE"; PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s . -p 'test_*.py' -q)
echo 99FOOD_BACKEND_V3_INSTALADO_DESABILITADO
echo NENHUM_PEDIDO_NENHUM_PLANO_ALTERADO
echo SEM_REFRESH_SEM_POST_SEM_ATIVACAO
