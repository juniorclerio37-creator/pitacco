#!/bin/bash
set -euo pipefail
umask 077
REF=1ca1423085ce05cdab243ea14d8dc171af474c3a
BASE=/root/pitacco-migration/99food-release-1ElURc/pacote
STAGE=$(mktemp -d /root/pitacco-migration/food99-consolidated-XXXXXX)
BACKUP=$(mktemp -d /root/pitacco-migration/backup-food99-consolidated-XXXXXX)
BROKER=/usr/local/libexec/pitacco-vps-broker
BROKER_REF=b43b9086623fae7bd50a7203961f8d00080029f3
CORE=0
CHANGED=0
EDGE_CHANGED=0
EDGE_OK=0
db(){ docker exec -i supabase-db psql -X -w -U postgres -d postgres -v ON_ERROR_STOP=1 "$@"; }
PACKAGE=(
 scripts/99food-sandbox-cycle.mjs
 scripts/99food-sandbox-worker.mjs
 scripts/99food-sandbox-token-upkeep.mjs
 supabase/functions/_shared/99food-sandbox-token-upkeep.mjs
 supabase/functions/_shared/99food-sandbox-preparation-adapter.mjs
)
EDGE=(_shared/99food-sandbox-preparation-adapter.mjs pitacco-99food-courier-code/index.ts)
cleanup(){
 rc=$?
 trap - EXIT
 set +e
 if [[ "$EDGE_CHANGED" == 1 && "$EDGE_OK" == 0 ]]; then
  for f in "${EDGE[@]}"; do cp -a -- "$BACKUP/edge/$f" "$MOUNT/$f" || rc=1; done
  echo EDGE_REVISAO_NAO_CONFIRMADA_ARQUIVOS_RESTAURADOS
 fi
 if [[ "$CHANGED" == 1 && "$CORE" == 0 ]]; then
  for f in "${PACKAGE[@]}"; do cp -a -- "$BACKUP/package/$f" "$BASE/$f" || rc=1; done
  cp -a -- "$BACKUP/broker" "$BROKER" || rc=1
  db < "$BACKUP/rollback.sql" || rc=1
  echo CORE_ROLLBACK_EXECUTADO
 fi
 rm -rf -- "$STAGE"
 echo "BACKUP: $BACKUP"
 exit "$rc"
}
trap cleanup EXIT
for c in gh git node flock systemctl docker python3 curl; do command -v "$c" >/dev/null; done
fetch(){
 local ref=$1 hash=$2 f=$3 dest=$4
 mkdir -p "$(dirname "$dest")"
 gh api "repos/juniorclerio37-creator/pitacco/contents/$f?ref=$ref" --jq '.content' | base64 -d > "$dest"
 [[ $(git hash-object "$dest") == "$hash" ]]
}
while read -r hash f; do
 fetch "$REF" "$hash" "$f" "$STAGE/$f"
 if [[ "$f" == *.mjs ]]; then node --check "$STAGE/$f"; fi
done <<'FILES'
30b52f89d09c5504394fe43ab8d31675063afc5f docs/sql/99food-sandbox-order-isolation.sql
1d8b0996b19d6be6bb4c977a6ae0691296fa9b06 docs/sql/99food-sandbox-pin-credential.sql
d198a93ed179fc8f6ae7beb48050ea9dac26b6a9 docs/sql/99food-sandbox-test-courier-push.sql
11a3238500e5189eb717535b7305ab706c8ad67a scripts/99food-sandbox-cycle.mjs
98260e1a43eb6836cb022dd6227b4ae1c86dceaa scripts/99food-sandbox-token-upkeep.mjs
60270b89fb8004cd7c612ca0f282d9a0499c96d7 scripts/99food-sandbox-worker.mjs
3694a5782884596bdd0deb08b98922c001f89b79 supabase/functions/_shared/99food-sandbox-preparation-adapter.mjs
7de6005b880a3aca7eb86b0808481f838af261f0 supabase/functions/_shared/99food-sandbox-token-upkeep.mjs
693ec1bb73eb0700f24ad01cc1b0335d6fad96a1 supabase/functions/pitacco-99food-courier-code/index.ts
FILES
fetch "$BROKER_REF" e83d9a397ade251a5c4dd3dfd852c6a82edf1de6 infra/vps-agent/broker.py "$STAGE/broker.py"
python3 -m py_compile "$STAGE/broker.py"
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
[[ $(db -qAt <<'SQL'
select not exists(select 1 from pitacco_private.food99_action_journal where store_id='1481c0c6-5b87-4737-9d1a-96ae5c1615d9' and state in ('reserved','api_acknowledged'))
and not exists(select 1 from pitacco_private.food99_preparation_requests where store_id='1481c0c6-5b87-4737-9d1a-96ae5c1615d9' and state='claimed')
and to_regprocedure('pitacco_private.food99_reserve_delivery_code_bound(uuid,uuid,uuid,text,uuid,uuid,integer,text,text,text,integer,text,bigint)') is null
and to_regprocedure('pitacco_private.food99_test_courier_push_allowed(uuid,uuid,uuid)') is null;
SQL
) == t ]]
while read -r hash f; do
 [[ -f "$BASE/$f" && ! -L "$BASE/$f" && $(git hash-object "$BASE/$f") == "$hash" ]]
 mkdir -p "$BACKUP/package/$(dirname "$f")"
 cp -a -- "$BASE/$f" "$BACKUP/package/$f"
done <<'OLD'
58fc1fcbce01f600b26a727e85fb482bcc69cb8f scripts/99food-sandbox-cycle.mjs
79d23624a1342f37c7fbb1fe2fe96e0806cf80f7 scripts/99food-sandbox-worker.mjs
8fe124adc6382ae86c47b0a5bed1aefc1029a442 scripts/99food-sandbox-token-upkeep.mjs
b355fe223f186fd013ffc1c955d864299323cc60 supabase/functions/_shared/99food-sandbox-token-upkeep.mjs
83d72e3c66389939548a3c0bb0c630e285df8be6 supabase/functions/_shared/99food-sandbox-preparation-adapter.mjs
OLD
[[ -f "$BROKER" && ! -L "$BROKER" && $(git hash-object "$BROKER") == 3427650ab89f8c6a1fa3b1c8a7b4df5643670b27 ]]
cp -a "$BROKER" "$BACKUP/broker"
db -qAt <<'SQL' > "$BACKUP/rollback.sql"
select 'BEGIN;';
select pg_get_functiondef('pitacco_private.food99_claim_preparation(uuid)'::regprocedure)||';';
select pg_get_functiondef('pitacco_private.enqueue_courier_push()'::regprocedure)||';';
select pg_get_functiondef('public.pitacco_claim_courier_push()'::regprocedure)||';';
select 'DROP FUNCTION IF EXISTS pitacco_private.food99_reserve_delivery_code_bound(uuid,uuid,uuid,text,uuid,uuid,integer,text,text,text,integer,text,bigint);';
select 'DROP FUNCTION IF EXISTS pitacco_private.food99_test_courier_push_allowed(uuid,uuid,uuid);';
select 'COMMIT;';
SQL
[[ $(grep -c '^CREATE OR REPLACE FUNCTION' "$BACKUP/rollback.sql") == 3 ]]
CHANGED=1
{
 for f in 99food-sandbox-order-isolation.sql 99food-sandbox-pin-credential.sql 99food-sandbox-test-courier-push.sql; do
  sed -E '/^(begin|commit);[[:space:]]*$/Id' "$STAGE/docs/sql/$f"
 done
} | db --single-transaction -f -
for f in "${PACKAGE[@]}"; do
 cp -- "$STAGE/$f" "$BASE/$f"
 node --check "$BASE/$f"
done
check
node "$BASE/scripts/99food-sandbox-worker.mjs" --check | python3 -c '
import json,sys
p=json.loads(next(s[len("99FOOD_PREFLIGHT "):] for s in sys.stdin if s.startswith("99FOOD_PREFLIGHT ")))
assert p["order_isolation"] is True
'
[[ $(db -qAt <<'SQL'
select has_function_privilege('pitacco_99food_courier','pitacco_private.food99_reserve_delivery_code_bound(uuid,uuid,uuid,text,uuid,uuid,integer,text,text,text,integer,text,bigint)','EXECUTE')
and not has_function_privilege('authenticated','pitacco_private.food99_reserve_delivery_code_bound(uuid,uuid,uuid,text,uuid,uuid,integer,text,text,text,integer,text,bigint)','EXECUTE');
SQL
) == t ]]
install -o root -g root -m 0755 "$STAGE/broker.py" "$BROKER.new"
mv -f -- "$BROKER.new" "$BROKER"
CORE=1
echo CORE_99FOOD_INSTALADO
# The shared Edge Runtime is deliberately NOT restarted. Require a live
# revision header; restore only its files if the runtime has not reloaded.
MOUNT=$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/home/deno/functions"}}{{.Source}}{{end}}{{end}}' supabase-edge-functions)
[[ "$MOUNT" == /* && -d "$MOUNT" && ! -L "$MOUNT" ]]
while read -r hash f; do
 [[ -f "$MOUNT/$f" && ! -L "$MOUNT/$f" && $(git hash-object "$MOUNT/$f") == "$hash" ]]
 mkdir -p "$BACKUP/edge/$(dirname "$f")"
 cp -a -- "$MOUNT/$f" "$BACKUP/edge/$f"
done <<'EDGEOLD'
83d72e3c66389939548a3c0bb0c630e285df8be6 _shared/99food-sandbox-preparation-adapter.mjs
9bc0345ff92604f2be15847894f3c2a627d3c867 pitacco-99food-courier-code/index.ts
EDGEOLD
EDGE_CHANGED=1
for f in "${EDGE[@]}"; do
 cp -- "$STAGE/supabase/functions/$f" "$MOUNT/$f"
done
for i in 1 2 3; do
 if curl -fsS --max-time 8 -X OPTIONS -H 'Origin: https://entregador.pitacco.com.br' -D - -o /dev/null 'https://api.pitacco.com.br/functions/v1/pitacco-99food-courier-code' | tr -d '\r' | grep -qi '^x-pitacco-99food-revision: pin-bound-v1$'; then
  EDGE_OK=1
  echo PIN_EDGE_REVISAO_ATIVA
  break
 fi
 sleep 3
done
if [[ "$EDGE_OK" != 1 ]]; then
 echo CORE_ATIVO_PIN_EDGE_REQUER_RELOAD_CONTROLADO
 exit 2
fi
echo FOOD99_CONSOLIDADO_INSTALADO
