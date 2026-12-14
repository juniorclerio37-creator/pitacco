#!/usr/bin/env bash
# Install the tested release with the independent admission switch OFF.
# Existing strict admissions remain active. No provider requests or real
# order tests are performed by this installer. Activation is intentionally
# excluded: live lifecycle and billing consumers have not been homologated.
set -euo pipefail
umask 077
APP=/opt/pitacco-99food-production/v4
STAGE=/opt/pitacco-99food-production/unified-candidate-d5821a82586cdc4f19bbec3efde251fea810143f-merge-v2
UNIT=pitacco-99food-production-unified-finance
test "$(id -u)" = 0
test -d "$APP" && test -d "$STAGE" && test ! -L "$STAGE"
test "$(cat "$STAGE/revision")" = d5821a82586cdc4f19bbec3efde251fea810143f
grep -qx UNIFIED_DISABLED_SCHEMA_REHEARSAL_OK "$STAGE/schema-rehearsal.log"
exec 9>/run/lock/pitacco-99food-unified-prepare.lock
flock -n 9
(
 cd "$STAGE"
 sha256sum -c --quiet release.sha256
)
(
 cd "$APP"
 sha256sum -c --quiet "$STAGE/active-source.sha256"
)
PY=$(command -v python3)
[[ "$PY" =~ ^/[a-zA-Z0-9_./-]+$ ]] && test -x "$PY"
psql_local() {
 docker exec -i supabase-db psql -X -qAt -U postgres -d postgres -v ON_ERROR_STOP=1 "$@"
}
test "$(psql_local -c "SELECT (to_regclass('pitacco_private.food99_operational_finance') IS NULL AND to_regprocedure('pitacco_private.food99_production_admit_operational(uuid,uuid,text,bigint,jsonb)') IS NULL AND to_regprocedure('pitacco_private.food99_promote_operational_finance(jsonb)') IS NULL)::text")" = true
for kind in service timer; do
 test "$(systemctl show -p LoadState --value "$UNIT.$kind")" = not-found
 test ! -e "/etc/systemd/system/$UNIT.$kind" && test ! -L "/etc/systemd/system/$UNIT.$kind"
done
# Re-run only the assembled release's tests; do not replay a production order.
(
 cd "$STAGE/tests"
 PYTHONPATH="$STAGE/runtime:$STAGE/tests" "$PY" -P -B -m unittest discover -s "$STAGE/tests" -t "$STAGE/tests" -p 'test_*.py' -q
)
B=$(mktemp -d /opt/pitacco-99food-production/unified-install-backup-XXXXXXXX)
mkdir "$B/files"
printf '%s\n' "$B" > "$B/backup-location"
modules=(operational_admission operational_receipt operational_database direct_financial_evidence direct_intake financial_omission verified_admission_retry customer_contact contact_source_patch finance_reconciliation completed_finance operational_payment finance_reconciliation_host unified_finance_host lifecycle_projection intake_worker order_actions plan_event partner_logistics own_delivery_plan own_delivery_executor)
for n in "${modules[@]}"; do
 f="$n.py"
 test -f "$STAGE/runtime/$f" && test ! -L "$STAGE/runtime/$f"
 test ! -L "$APP/$f"
 if [[ -e "$APP/$f" ]]; then
  test -f "$APP/$f"
  cp -p -- "$APP/$f" "$B/files/$f"
 else
  printf '%s\n' "$f" >> "$B/new-files"
 fi
done
# Backup the exact five existing definitions; CREATE OR REPLACE preserves ACLs.
psql_local > "$B/original-functions.sql" <<'SQL'
SELECT pg_get_functiondef(x::regprocedure)||';'
FROM unnest(ARRAY[
 'pitacco_private.food99_production_complete_native(text,uuid,bigint,bigint)',
 'pitacco_private.food99_production_record_partner(text,uuid,bigint,integer,integer,bigint)',
 'pitacco_private.food99_production_can_send(uuid,boolean)',
 'pitacco_private.food99_production_reconcile_cancel(text,uuid,integer,bigint)',
 'pitacco_private.courier_payment_details(jsonb,numeric)']) x;
SQL
test -s "$B/original-functions.sql"
# Reuse precisely the staged and previously rehearsed transaction. Assert a
# single outer transaction and replace only its final ROLLBACK with COMMIT.
"$PY" - "$STAGE/schema.sql" "$B/install.sql" <<'PY'
import re,sys
from pathlib import Path
s=Path(sys.argv[1]).read_text()
tx=re.findall(r'^(?:BEGIN|COMMIT|ROLLBACK);$',s,re.M|re.I)
if tx!=["BEGIN;","ROLLBACK;"] or not s.endswith("ROLLBACK;\nSELECT 'UNIFIED_DISABLED_SCHEMA_REHEARSAL_OK';\n"):
    raise SystemExit("UNIFIED_SCHEMA_TRANSACTION_CONTRACT")
s=s.removesuffix("ROLLBACK;\nSELECT 'UNIFIED_DISABLED_SCHEMA_REHEARSAL_OK';\n")+"COMMIT;\nSELECT 'UNIFIED_DISABLED_SCHEMA_INSTALLED';\n"
Path(sys.argv[2]).write_text(s)
PY
cat > "$B/$UNIT.service" <<EOF
[Unit]
Description=Pitacco 99Food independent payment and terminal accounting
After=network-online.target docker.service
Wants=network-online.target

[Service]
Type=oneshot
User=root
WorkingDirectory=$APP
ExecStart=$PY -B $APP/unified_finance_host.py once
UMask=0077
Nice=5
TimeoutStartSec=150
EOF
cat > "$B/$UNIT.timer" <<EOF
[Unit]
Description=Pitacco 99Food bounded payment and reconciliation retries

[Timer]
OnBootSec=40s
OnUnitInactiveSec=15s
AccuracySec=3s
Unit=$UNIT.service

[Install]
WantedBy=timers.target
EOF
systemd-analyze verify "$B/$UNIT.service" "$B/$UNIT.timer"
schema_committed=0
files_started=0
units_started=0
done_ok=0
restore_file() {
 local name="$1" tmp
 if [[ -f "$B/files/$name" ]]; then
  tmp=$(mktemp "$APP/.restore-XXXXXXXX")
  cp -p -- "$B/files/$name" "$tmp"
  mv -fT -- "$tmp" "$APP/$name"
 elif [[ -f "$B/new-files" ]] && grep -Fxq "$name" "$B/new-files"; then
  rm -f -- "$APP/$name"
 fi
}
cleanup() {
 local rc=$?
 trap - EXIT
 if (( done_ok )); then exit "$rc"; fi
 set +e
 if (( units_started )); then
  systemctl disable --now "$UNIT.timer" >/dev/null 2>&1
  systemctl stop "$UNIT.service" >/dev/null 2>&1
  rm -f -- "/etc/systemd/system/$UNIT.service" "/etc/systemd/system/$UNIT.timer"
  systemctl daemon-reload
 fi
 if (( files_started )); then
  # Restore changed existing entrypoints first, then supporting modules.
  for ((i=${#modules[@]}-1;i>=0;i--)); do restore_file "${modules[i]}.py"; done
 fi
 # The committed schema remains disabled if any subsequent host step fails.
 # Never drop a table that might already contain operational orders. The
 # exact prior definitions and file backups remain available to the operator.
 if (( schema_committed )); then
  echo 'UNIFIED_SCHEMA_INSTALLED_BUT_ADMISSION_DISABLED' >&2
 fi
 printf 'UNIFIED_INSTALL_STOPPED backup=%s\n' "$B" >&2
 exit "$rc"
}
trap cleanup EXIT
psql_local < "$B/install.sql" | tee "$B/install.log"
grep -qx UNIFIED_DISABLED_SCHEMA_INSTALLED "$B/install.log"
schema_committed=1
# No worker replacement can admit an independent order before this assertion.
test "$(psql_local -c "SELECT (NOT EXISTS(SELECT 1 FROM pitacco_private.food99_production_pilot WHERE operational_admission_enabled) AND NOT EXISTS(SELECT 1 FROM pitacco_private.food99_operational_finance))::text")" = true
(
 cd "$APP"
 sha256sum -c --quiet "$STAGE/active-source.sha256"
)
files_started=1
for n in "${modules[@]}"; do
 f="$n.py"
 if [[ -f "$APP/$f" ]] && cmp -s "$APP/$f" "$STAGE/runtime/$f"; then continue; fi
 tmp=$(mktemp "$APP/.unified-XXXXXXXX")
 if [[ -e "$APP/$f" ]]; then
  cp -p -- "$APP/$f" "$tmp"
  cat "$STAGE/runtime/$f" > "$tmp"
 else
  install -m 0644 "$STAGE/runtime/$f" "$tmp"
 fi
 mv -fT -- "$tmp" "$APP/$f"
done
(
 cd "$APP"
 "$PY" -B unified_finance_host.py check
 "$PY" -B - <<'PY'
from intake_worker import OperationalDatabase
from token_reader import read_token
from event_codec import host_codec
db=OperationalDatabase()
if db.admission_enabled() is not True:
    raise SystemExit("UNIFIED_EXISTING_ADMISSION_NOT_READY")
if db.operational_admission_enabled() is not False:
    raise SystemExit("UNIFIED_ADMISSION_SWITCH_UNEXPECTED")
read_token()
host_codec()
print("UNIFIED_INTAKE_IMPORTS_AND_TOKEN_OK")
PY
)
units_started=1
install -m 0644 "$B/$UNIT.service" "/etc/systemd/system/$UNIT.service"
install -m 0644 "$B/$UNIT.timer" "/etc/systemd/system/$UNIT.timer"
systemd-analyze verify "/etc/systemd/system/$UNIT.service" "/etc/systemd/system/$UNIT.timer"
systemctl daemon-reload
systemctl start "$UNIT.service"
test "$(systemctl show -p Result --value "$UNIT.service")" = success
systemctl enable --now "$UNIT.timer"
systemctl is-active --quiet "$UNIT.timer"
psql_local -c "SELECT 'UNIFIED_INSTALL_STATE '||jsonb_build_object('legacy_admission_enabled',(SELECT count(*) FROM pitacco_private.food99_production_pilot WHERE enabled),'independent_admission_enabled',(SELECT count(*) FROM pitacco_private.food99_production_pilot WHERE operational_admission_enabled),'operational_orders',(SELECT count(*) FROM pitacco_private.food99_operational_finance))::text"
test "$(psql_local -c "SELECT (NOT EXISTS(SELECT 1 FROM pitacco_private.food99_production_pilot WHERE operational_admission_enabled))::text")" = true
done_ok=1
echo "UNIFIED_BACKUP $B"
echo 'UNIFIED_RELEASE_INSTALLED_DISABLED'
