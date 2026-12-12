#!/bin/bash
set -euo pipefail
umask 077
REF=93888035d717e13f51e7f55f3fffc4d6bb3c190b
BASE=/root/pitacco-migration/99food-release-1ElURc/pacote
STAGE=$(mktemp -d /root/pitacco-migration/food99-order-isolation-XXXXXX)
BACKUP=$(mktemp -d /root/pitacco-migration/backup-food99-order-isolation-XXXXXX)
FILES=(scripts/99food-sandbox-cycle.mjs scripts/99food-sandbox-worker.mjs)
CHANGED=0
SUCCESS=0
db(){
 docker exec -i supabase-db psql -X -w -U postgres -d postgres -v ON_ERROR_STOP=1 "$@"
}
cleanup(){
 rc=$?
 trap - EXIT
 if [[ "$CHANGED" == 1 && "$SUCCESS" == 0 ]]; then
  set +e
  failed=0
  for f in "${FILES[@]}"; do cp -a -- "$BACKUP/$f" "$BASE/$f" || failed=1; done
  db < "$BACKUP/rollback.sql" || failed=1
  if [[ "$failed" == 0 ]]; then echo ROLLBACK_APLICADO; else echo ROLLBACK_INCOMPLETO; rc=1; fi
 fi
 rm -rf -- "$STAGE"
 exit "$rc"
}
trap cleanup EXIT
for c in gh git node flock systemctl docker python3; do command -v "$c" >/dev/null; done
[[ -d "$BASE/scripts" && ! -L "$BASE/scripts" ]]
while read -r HASH F; do
 mkdir -p "$STAGE/$(dirname "$F")"
 gh api "repos/juniorclerio37-creator/pitacco/contents/$F?ref=$REF" --jq '.content' | base64 -d > "$STAGE/$F"
 [[ $(git hash-object "$STAGE/$F") == "$HASH" ]]
 if [[ "$F" == *.mjs ]]; then node --check "$STAGE/$F"; fi
done <<'FILES'
30b52f89d09c5504394fe43ab8d31675063afc5f docs/sql/99food-sandbox-order-isolation.sql
ad92e6b2d39017c5f518c59eb61d579e8a2d31d0 scripts/99food-sandbox-cycle.mjs
60270b89fb8004cd7c612ca0f282d9a0499c96d7 scripts/99food-sandbox-worker.mjs
FILES
exec 9>>/root/pitacco-migration/99food-active-preview.lock
flock -w 250 9
export PITACCO_99FOOD_CYCLE_LOCK=held
for u in pitacco-99food-token-renewal.timer pitacco-99food-token-renewal.service; do
 s=$(systemctl show -p ActiveState --value "$u")
 [[ "$s" == inactive || "$s" == failed ]]
done
systemctl is-active --quiet pitacco-99food-sandbox-cycle.timer
check(){
 node "$BASE/scripts/99food-sandbox-cycle.mjs" --check | python3 -c '
import json,sys
p=json.loads(sys.stdin.read().split("99FOOD_CYCLE ",1)[1])
assert p["status"]=="check" and p["isolated"] is True and p["legacySafe"] is True
assert p["reservations"]==0
'
}
check
[[ $(git hash-object "$BASE/scripts/99food-sandbox-cycle.mjs") == 58fc1fcbce01f600b26a727e85fb482bcc69cb8f ]]
[[ $(git hash-object "$BASE/scripts/99food-sandbox-worker.mjs") == 79d23624a1342f37c7fbb1fe2fe96e0806cf80f7 ]]
for f in "${FILES[@]}"; do
 [[ -f "$BASE/$f" && ! -L "$BASE/$f" ]]
 mkdir -p "$BACKUP/$(dirname "$f")"
 cp -a -- "$BASE/$f" "$BACKUP/$f"
done
db -qAt <<'SQL' > "$BACKUP/rollback.sql"
select 'BEGIN;';
select pg_get_functiondef('pitacco_private.food99_claim_preparation(uuid)'::regprocedure)||';';
select 'COMMIT;';
SQL
grep -q 'CREATE OR REPLACE FUNCTION' "$BACKUP/rollback.sql"
grep -q 'retry_not_before' "$BACKUP/rollback.sql"
! grep -q 'prior.order_id=food99_preparation_requests.order_id' "$BACKUP/rollback.sql"
CHANGED=1
db < "$STAGE/docs/sql/99food-sandbox-order-isolation.sql"
for f in "${FILES[@]}"; do
 cp -- "$STAGE/$f" "$BASE/$f"
 node --check "$BASE/$f"
done
check
node "$BASE/scripts/99food-sandbox-worker.mjs" --check | python3 -c '
import json,sys
p=json.loads(next(s[len("99FOOD_PREFLIGHT "):] for s in sys.stdin if s.startswith("99FOOD_PREFLIGHT ")))
assert p["order_isolation"] is True
'
SUCCESS=1
echo FOOD99_ORDER_ISOLATION_INSTALLED
echo "BACKUP: $BACKUP"
