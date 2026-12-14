#!/usr/bin/env bash
# Prepare one immutable release beside v4. Never change running workers,
# existing orders, or production pilot. Live DDL is rollback-only.
set -euo pipefail
umask 077
APP=/opt/pitacco-99food-production/v4
PARENT=/opt/pitacco-99food-production
REV=d5821a82586cdc4f19bbec3efde251fea810143f
test "$(id -u)" = 0
test -d "$APP"
exec 9>/run/lock/pitacco-99food-unified-prepare.lock
flock -n 9
T=$(mktemp -d "$PARENT/.unified-stage-XXXXXXXX")
cleanup() { rm -rf -- "$T"; }
trap cleanup EXIT
mkdir "$T/runtime" "$T/tests"
fetch() {
  local response="$T/.download.json" expected
  gh api "repos/juniorclerio37-creator/pitacco/contents/$1?ref=$REV" > "$response"
  expected=$(jq -er '.sha | select(test("^[a-f0-9]{40}$"))' "$response")
  jq -er '.content' "$response" | base64 -d > "$T/$2"
  test "$(git hash-object "$T/$2")" = "$expected"
  rm -f "$response"
}
# Record the exact active snapshot first. It is never overwritten by this script.
(
  cd "$APP"
  find . -maxdepth 1 -type f -name '*.py' ! -name 'test_*.py' -print0 | sort -z | xargs -0 sha256sum
) > "$T/active-source.sha256"
mkdir "$T/base" "$T/proposed"
BASE=4e1c3bae3b21d9039bab235a76d8f8b02b321207
fetch_at() {
  local revision="$1" path="$2" output="$3" response="$T/.download.json" expected
  gh api "repos/juniorclerio37-creator/pitacco/contents/$path?ref=$revision" > "$response"
  expected=$(jq -er '.sha | select(test("^[a-f0-9]{40}$"))' "$response")
  jq -er '.content' "$response" | base64 -d > "$output"
  test "$(git hash-object "$output")" = "$expected"
  rm -f "$response"
}
test "$(sha256sum "$APP/admission_worker.py" | cut -d' ' -f1)" = e202579dc87f653a11773dcddc47a3e99e1b0a72137641c92f4fc0e3610c9df5
while IFS= read -r -d '' p; do
  cp -p -- "$p" "$T/runtime/$(basename "$p")"
done < <(find "$APP" -maxdepth 1 -type f -name '*.py' ! -name 'test_*.py' -print0)

# Merge only our reviewed source delta, never replace a divergent live
# lifecycle worker with a repository snapshot. Accumulate every conflict.
failures=()
for n in intake_worker order_actions plan_event partner_logistics own_delivery_plan own_delivery_executor; do
  name="$n.py"
  test -f "$APP/$name" && test ! -L "$APP/$name"
  fetch_at "$BASE" "infra/99food-production/$name" "$T/base/$name"
  fetch "infra/99food-production/$name" "proposed/$name"
  if cmp -s "$T/runtime/$name" "$T/base/$name"; then
    cp -- "$T/proposed/$name" "$T/runtime/$name"
    printf 'UNIFIED_SOURCE_MATCH %s\n' "$name"
  elif cmp -s "$T/runtime/$name" "$T/proposed/$name"; then
    printf 'UNIFIED_SOURCE_ALREADY_MATCHES %s\n' "$name"
  elif git merge-file -p "$T/runtime/$name" "$T/base/$name" "$T/proposed/$name" > "$T/merged.py"; then
    mv -- "$T/merged.py" "$T/runtime/$name"
    printf 'UNIFIED_SOURCE_MERGED %s\n' "$name"
  else
    rm -f "$T/merged.py"
    failures+=("$name")
    printf 'UNIFIED_SOURCE_CONFLICT %s active_sha256=%s\n' "$name" "$(sha256sum "$APP/$name" | cut -d' ' -f1)" >&2
  fi
done
if (( ${#failures[@]} )); then
  printf 'UNIFIED_SOURCE_CONFLICTS %s\n' "${failures[*]}" >&2
  exit 1
fi
# Additional candidate modules are staged separately. Record any existing
# differences for future deployment review, without altering live sources.
for n in operational_admission operational_receipt operational_database direct_financial_evidence direct_intake financial_omission verified_admission_retry customer_contact contact_source_patch finance_reconciliation completed_finance operational_payment finance_reconciliation_host unified_finance_host lifecycle_projection; do
  fetch "infra/99food-production/$n.py" "proposed/$n.py"
  if [[ -e "$T/runtime/$n.py" ]] && ! cmp -s "$T/runtime/$n.py" "$T/proposed/$n.py"; then
    printf 'UNIFIED_MODULE_CANDIDATE_DIFFERS %s\n' "$n.py" | tee -a "$T/module-differences.log"
  fi
  cp -- "$T/proposed/$n.py" "$T/runtime/$n.py"
done
for n in project_order operational_admission operational_payment completed_finance direct_intake unified_lifecycle operational_receipt finance_reconciliation direct_financial_evidence financial_omission verified_admission_retry customer_contact; do
  fetch "infra/99food-production/test_$n.py" "tests/test_$n.py"
done
fetch docs/sql/99food-unified-disabled-schema.sql schema.sql
(
  cd "$T/tests"
  PYTHONPATH="$T/runtime:$T/tests" python3 -P -B -m unittest discover -s "$T/tests" -t "$T/tests" -p 'test_*.py' -q
)
(
  cd "$T"
  PYTHONPATH="$T/runtime" python3 -P -B - "$T/runtime" <<'PY'
import ast,sys
from pathlib import Path
root=Path(sys.argv[1])
for p in root.glob("*.py"):ast.parse(p.read_bytes(),filename=str(p))
import intake_worker,order_actions,plan_event,partner_logistics,own_delivery_plan,own_delivery_executor,unified_finance_host
from database_adapter import Database
if not Database().admission_privacy_ready():raise SystemExit("UNIFIED_DATABASE_PRIVACY_BLOCKED")
print("UNIFIED_HOST_IMPORTS_OK")
PY
)
# One transaction, containing only DDL and regression SELECTs, always rolls back.
docker exec -i supabase-db psql -X -qAt -U postgres -d postgres -v ON_ERROR_STOP=1 < "$T/schema.sql" | tee "$T/schema-rehearsal.log"
grep -qx 'UNIFIED_DISABLED_SCHEMA_REHEARSAL_OK' "$T/schema-rehearsal.log"
(
  cd "$APP"
  sha256sum -c --quiet "$T/active-source.sha256"
)
rm -rf -- "$T/base" "$T/proposed"
(
  cd "$T"
  find runtime tests -type f -name '*.py' -print0 | sort -z | xargs -0 sha256sum
  sha256sum schema.sql
) > "$T/release.sha256"
printf '%s\n' "$REV" > "$T/revision"
DEST="$PARENT/unified-candidate-$REV-merge-v2"
test ! -e "$DEST"
mv -- "$T" "$DEST"
trap - EXIT
printf 'UNIFIED_PACKAGE_STAGED %s\n' "$DEST"
echo 'UNIFIED_PRODUCTION_SWITCH_UNCHANGED'
