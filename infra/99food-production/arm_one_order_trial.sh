#!/usr/bin/env bash
# One real order, only with verified operational payment. No simulated order,
# automatic purchase, provider POST, or early accounting. Normal admission
# remains enabled and the one-order switch expires or disarms after success.
set -euo pipefail
umask 077
APP=/opt/pitacco-99food-production/v4
STAGE=/opt/pitacco-99food-production/unified-candidate-d5821a82586cdc4f19bbec3efde251fea810143f-merge-v2
REV=5cd0c10ad773e219a82a39253bd6063ad8ec7ff8
test "$(id -u)" = 0
test -d "$APP" && test -d "$STAGE"
exec 9>/run/lock/pitacco-99food-unified-prepare.lock
flock -n 9
T=$(mktemp -d)
trap 'rm -rf -- "$T"' EXIT
fetch() {
 local src="$1" dest="$2" meta="$T/.download.json" expected
 gh api "repos/juniorclerio37-creator/pitacco/contents/$src?ref=$REV" > "$meta"
 expected=$(jq -er '.sha | select(test("^[a-f0-9]{40}$"))' "$meta")
 jq -er '.content' "$meta" | base64 -d > "$dest"
 test "$(git hash-object "$dest")" = "$expected"
 rm -f "$meta"
}
psql_local() {
 docker exec -i supabase-db psql -X -qAt -U postgres -d postgres -v ON_ERROR_STOP=1 "$@"
}
systemctl is-active --quiet pitacco-99food-production-unified-finance.timer
test "$(systemctl show -p Result --value pitacco-99food-production-unified-finance.service)" = success
test "$(psql_local -c "SELECT (EXISTS(SELECT 1 FROM pitacco_private.food99_production_pilot WHERE store_id='8732707e-e0e4-47af-b930-3e7d2d9042b9' AND enabled AND actions_enabled AND partner_status_enabled AND delivery_enabled AND own_logistics_enabled AND NOT operational_admission_enabled) AND NOT EXISTS(SELECT 1 FROM pitacco_private.food99_operational_finance) AND pitacco_private.control_store_order_gate('8732707e-e0e4-47af-b930-3e7d2d9042b9'::uuid)->>'orders_blocked'='false' AND pitacco_private.control_store_order_gate('8732707e-e0e4-47af-b930-3e7d2d9042b9'::uuid)->>'plan_access'='ready')::text")" = true
test ! -L "$APP/intake_worker.py" && test -f "$APP/intake_worker.py"
cmp -s "$APP/intake_worker.py" "$STAGE/runtime/intake_worker.py"
test ! -e "$APP/one_order_trial.py" && test ! -L "$APP/one_order_trial.py"
mkdir "$T/tests" "$T/runtime"
fetch infra/99food-production/one_order_trial.py "$T/runtime/one_order_trial.py"
fetch infra/99food-production/test_one_order_trial.py "$T/tests/test_one_order_trial.py"
fetch docs/sql/99food-operational-one-order-trial.sql "$T/trial.sql"
cp -p "$STAGE/tests/"test_*.py "$T/tests/"
(
 cd "$T/tests"
 PYTHONPATH="$T/runtime:$APP:$T/tests" python3 -P -B -m unittest discover -s "$T/tests" -t "$T/tests" -p 'test_*.py' -q
)
python3 - "$APP/intake_worker.py" "$T/runtime/intake_worker.py" <<'PY'
import ast,sys
from pathlib import Path
s=Path(sys.argv[1]).read_text()
old="from direct_intake import process_direct_order"
new="from one_order_trial import process_trial as process_direct_order"
if s.count(old)!=1 or 'operational_admission_enabled' not in s:
    raise SystemExit("TRIAL_INTAKE_CONTRACT_CHANGED")
s=s.replace(old,new)
ast.parse(s)
Path(sys.argv[2]).write_text(s)
PY
# First validate the new RPC against the real schema in a rollback transaction.
python3 - "$T/trial.sql" "$T/rehearse.sql" <<'PY'
import re,sys
from pathlib import Path
s=Path(sys.argv[1]).read_text()
if len(re.findall(r'^(?:begin|commit|rollback);$',s,re.M|re.I))!=2 or not s.endswith("commit;\n"):
    raise SystemExit("TRIAL_SQL_CONTRACT")
s=s.removesuffix("commit;\n")+"""DO $check$
BEGIN
 IF has_function_privilege('authenticated','pitacco_private.food99_admit_operational_trial(uuid,uuid,text,bigint,jsonb,jsonb)','EXECUTE')
 OR has_function_privilege('anon','pitacco_private.food99_admit_operational_trial(uuid,uuid,text,bigint,jsonb,jsonb)','EXECUTE')
 OR has_function_privilege('service_role','pitacco_private.food99_admit_operational_trial(uuid,uuid,text,bigint,jsonb,jsonb)','EXECUTE')
 THEN RAISE EXCEPTION 'TRIAL_PRIVATE_RPC';END IF;
END $check$;
rollback;
SELECT 'ONE_ORDER_TRIAL_SCHEMA_OK';
"""
Path(sys.argv[2]).write_text(s)
PY
psql_local < "$T/rehearse.sql" | tee "$T/rehearse.log"
grep -qx ONE_ORDER_TRIAL_SCHEMA_OK "$T/rehearse.log"
# No independent admission is enabled during installation.
psql_local < "$T/trial.sql"
B=$(mktemp -d /opt/pitacco-99food-production/one-order-trial-backup-XXXXXXXX)
cp -p -- "$APP/intake_worker.py" "$B/intake_worker.py"
# Serialize with the running intake (if any). Never stop existing timers.
exec 8>/run/lock/pitacco-99food-production-intake.lock
flock -w 30 8
cmp -s "$APP/intake_worker.py" "$B/intake_worker.py"
installed=0
armed=0
done_ok=0
cleanup() {
 local rc=$?
 trap - EXIT
 set +e
 if (( ! done_ok )); then
  if (( armed )); then
   psql_local -c "UPDATE pitacco_private.food99_production_pilot SET operational_admission_enabled=false,operational_trial_until=NULL WHERE store_id='8732707e-e0e4-47af-b930-3e7d2d9042b9'" >/dev/null
  fi
  if (( installed )); then
   cp -p -- "$B/intake_worker.py" "$APP/.trial-restore.py"
   mv -fT -- "$APP/.trial-restore.py" "$APP/intake_worker.py"
   # Keep the harmless module if an importing process still references it.
  fi
  echo "ONE_ORDER_TRIAL_STOPPED backup=$B" >&2
 fi
 rm -rf -- "$T"
 exit "$rc"
}
trap cleanup EXIT
install -m 0644 "$T/runtime/one_order_trial.py" "$APP/one_order_trial.py"
installed=1
cp -p -- "$APP/intake_worker.py" "$APP/.trial-intake.py"
cat "$T/runtime/intake_worker.py" > "$APP/.trial-intake.py"
mv -fT -- "$APP/.trial-intake.py" "$APP/intake_worker.py"
(
 cd "$APP"
 python3 -B - <<'PY'
import intake_worker
from one_order_trial import process_trial
from operational_database import OperationalDatabase
if intake_worker.process_direct_order is not process_trial:raise SystemExit("TRIAL_IMPORT_NOT_ACTIVE")
db=OperationalDatabase()
if not db.admission_privacy_ready() or db.operational_admission_enabled():raise SystemExit("TRIAL_HOST_NOT_READY")
print("ONE_ORDER_TRIAL_HOST_READY")
PY
)
# Only the existing pilot, only two hours, and the first atomic successful
# admission closes the window automatically. No historical reimport.
armed=1
psql_local <<'SQL'
BEGIN;
SET LOCAL lock_timeout='2s';
DO $arm$
DECLARE affected integer;
BEGIN
 UPDATE pitacco_private.food99_production_pilot p SET operational_admission_enabled=true,
 operational_trial_until=clock_timestamp()+interval '2 hours'
 WHERE p.store_id='8732707e-e0e4-47af-b930-3e7d2d9042b9' AND p.enabled AND p.actions_enabled
 AND p.partner_status_enabled AND p.delivery_enabled AND p.own_logistics_enabled
 AND NOT p.operational_admission_enabled
 AND NOT EXISTS(SELECT 1 FROM pitacco_private.food99_operational_finance WHERE store_id=p.store_id);
 GET DIAGNOSTICS affected=ROW_COUNT;
 IF affected<>1 THEN RAISE EXCEPTION 'ONE_ORDER_TRIAL_ARM_FAILED';END IF;
END $arm$;
COMMIT;
SELECT 'ONE_ORDER_TRIAL_ARMED '||jsonb_build_object('max_orders',1,'expires_at',operational_trial_until,
 'legacy_admission_enabled',enabled,'independent_admission_enabled',operational_admission_enabled)::text
FROM pitacco_private.food99_production_pilot WHERE store_id='8732707e-e0e4-47af-b930-3e7d2d9042b9';
SQL
done_ok=1
echo "ONE_ORDER_TRIAL_BACKUP $B"
echo 'ONE_ORDER_TRIAL_READY'
