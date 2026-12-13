#!/usr/bin/env bash
# Validate the dedicated public route end to end without accepting live events.
set +x
set -euo pipefail
umask 077
[[ $(id -u) == 0 ]]
BASE=/opt/pitacco-99food-production/v2
[[ -d "$BASE" && ! -L "$BASE" && $(stat -c '%u:%a' "$BASE") == 0:700 ]]
exec 9>/root/pitacco-migration/99food-production-stage.lock
flock -n 9
check_gates() {
 [[ $(docker exec supabase-db psql -X -w -qAt -U postgres -d postgres -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM pitacco_private.food99_production_pilot WHERE enabled OR actions_enabled OR print_enabled OR delivery_enabled") == 0 ]]
}
check_gates
for name in intake action; do
 if systemctl is-active --quiet "pitacco-99food-production-$name.timer"; then exit 1; fi
done
systemctl is-active --quiet pitacco-99food-production-receiver.service
WORK=$(mktemp -d)
trap 'rm -rf -- "$WORK"' EXIT
mkdir "$WORK/new" "$WORK/old"
while read -r hash name; do
 [[ "$name" == receiver.py || "$name" == receiver_service.py || "$name" == test_receiver.py ]]
 gh api "repos/juniorclerio37-creator/pitacco/contents/infra/99food-production/$name?ref=90b763fb540038667afb7d5ca1c28994b3e5f245" --jq '.content' | base64 -d > "$WORK/new/$name"
 [[ $(git hash-object "$WORK/new/$name") == "$hash" ]]
 [[ -f "$BASE/$name" && ! -L "$BASE/$name" ]]
 cp -p "$BASE/$name" "$WORK/old/$name"
done <<'MANIFEST'
47537282b0b99a188d6c98c8286cb2df4e4bd11e receiver.py
92b0512e67b922dbdcf762becf6b2344505a1a9b receiver_service.py
0133cb5fd1360f8a83ab80b7da8253e094cb25ba test_receiver.py
MANIFEST
# Exercise the exact new code in isolation with the installed dependencies.
mkdir "$WORK/test"
cp "$BASE"/*.py "$WORK/test/"
cp "$WORK/new"/*.py "$WORK/test/"
(cd "$WORK/test"; PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s . -p 'test_*.py' -q)
for path in "$WORK/new/"*.py; do
 install -o root -g root -m 0600 "$path" "$BASE/${path##*/}"
done
rollback() {
 for path in "$WORK/old/"*.py; do
  install -o root -g root -m 0600 "$path" "$BASE/${path##*/}"
 done
 systemctl restart pitacco-99food-production-receiver.service
}
if ! systemctl restart pitacco-99food-production-receiver.service; then
 rollback; exit 1
fi
# Public dummy callbacks cannot become real orders: pilot is off and
# fake signatures are used, no real customer or credential data.
probe() {
 local url=$1 expected=$2 code
 rm -f "$WORK/response.json"
 code=$(curl --silent --show-error --max-time 8 --output "$WORK/response.json" --write-out '%{http_code}' --header 'Content-Type: application/json' --header 'didi-header-sign: 00000000000000000000000000000000' --data-binary '{}' "$url") || return 1
 [[ "$code" == 503 ]] || return 1
 python3 - "$WORK/response.json" "$expected" <<'PY'
import json,sys
d=json.load(open(sys.argv[1]))
assert d=={"errno":1,"errmsg":sys.argv[2]}
PY
}
# Type=simple returns before Python binds the socket. Readiness is proved by
# the expected HTTP reply, not by the systemd active state alone.
ready=false
for i in $(seq 1 24); do
 if probe http://127.0.0.1:18796/99food/production disabled 2>/dev/null; then
  ready=true
  break
 fi
 if systemctl is-failed --quiet pitacco-99food-production-receiver.service; then
  break
 fi
 sleep 0.5
done
if [[ "$ready" != true ]]; then
 echo RECEPTOR_LOCAL_NAO_PRONTO
 systemctl show pitacco-99food-production-receiver.service -p ActiveState -p SubState -p Result -p ExecMainStatus
 journalctl -u pitacco-99food-production-receiver.service -n 12 --no-pager -o cat
 rollback; exit 1
fi
echo RECEPTOR_LOCAL_VALIDADO
if ! probe https://api.pitacco.com.br/99food/production disabled; then
 echo ROTA_TUNEL_NAO_CONFIRMADA
 [[ ! -f "$WORK/response.json" ]] || python3 -c 'import json,sys;d=json.load(open(sys.argv[1]));print("ERRNO=",d.get("errno"))' "$WORK/response.json" 2>/dev/null || true
 rollback; exit 1
fi
if ! probe https://pitacco.com.br/api/integrations/webhooks/99food/production "receiver rejected"; then
 echo ROTA_PUBLICA_NAO_CONFIRMADA
 [[ ! -f "$WORK/response.json" ]] || python3 -c 'import json,sys;d=json.load(open(sys.argv[1]));print("ERRNO=",d.get("errno"))' "$WORK/response.json" 2>/dev/null || true
 rollback; exit 1
fi
check_gates
echo WEBHOOK_PUBLICO_99FOOD_PONTA_A_PONTA_OK
echo PILOTO_DESATIVADO_SEM_ACK_SEM_PEDIDOS
