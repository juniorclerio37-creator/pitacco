#!/usr/bin/env bash
# Continuous pilot: only the authorized production store. Never modify a plan
# or a sandbox, replay old events, or POST a synthetic order to the provider.
set +x
set -euo pipefail
umask 077
REPO=juniorclerio37-creator/pitacco
REF=e811abb2b62b8812508214e1b60459d841e6e2c9
BASE=/opt/pitacco-99food-production/v4
ROOT=/root/pitacco-migration
S=8732707e-e0e4-47af-b930-3e7d2d9042b9
P=pitacco-99food-production
[[ $(id -u) == 0 && ! -L "$BASE" && $(stat -c '%u:%a' "$BASE") == 0:700 ]]
exec 9>"$ROOT/99food-production-stage.lock"
flock -n 9
WORK=$(mktemp -d "$ROOT/.food99-activation-XXXXXX")
STARTED=0
GATES=0
LIVE=0
DONE=0
sql(){ docker exec -i supabase-db psql -X -w -qAt -U postgres -d postgres -v ON_ERROR_STOP=1 "$@"; }
cleanup(){
 rc=$?
 trap - EXIT
 if [[ "$DONE" == 0 ]]; then
  if [[ "$LIVE" == 1 ]]; then
   # Once the receiver may have acknowledged an event, never erase it,
   # turn off its consumers or silently revert the commercial gates.
   systemctl stop "$P-receiver.service" || true
   systemctl disable "$P-receiver.service" >/dev/null 2>&1 || true
   echo RECEPCAO_INTERROMPIDA_PRESERVAR_FILA_REVISAR_ANTES_DE_REATIVAR
  elif [[ "$STARTED" == 1 ]]; then
   for name in intake action logistics renewal; do systemctl disable --now "$P-$name.timer" >/dev/null 2>&1 || true; done
   if [[ "$GATES" == 1 ]]; then
    sql -c "UPDATE pitacco_private.food99_production_pilot SET enabled=false,actions_enabled=false,delivery_enabled=false,print_enabled=false,own_logistics_enabled=false WHERE store_id='$S' AND NOT EXISTS(SELECT 1 FROM pitacco_private.food99_production_admissions) AND NOT EXISTS(SELECT 1 FROM pitacco_private.food99_production_actions)" || true
   fi
   echo ATIVACAO_NAO_CONFIRMADA_USAR_APP_OFICIAL
  fi
 fi
 rm -rf -- "$WORK"
 exit "$rc"
}
trap cleanup EXIT
# Approved exact revisions; no waiting or skipping validations.
for spec in '0dae428fac450461d65ccfd14b47ca5b2ab58589|push|Pitacco Site — publicar painel e cardápio na Cloudflare' '0dae428fac450461d65ccfd14b47ca5b2ab58589|push|Pitacco Windows' 'b53d7810c96dd069a2e1650c1bea8c46ff9748ac|push|Pitacco Entregador — publicar interface oficial' '1b4e72752c5c02a84268fcd348d5da79073e8824|pull_request|99Food production verification'; do
 IFS='|' read -r rev event name <<< "$spec"
 gh api "repos/$REPO/actions/runs?head_sha=$rev&event=$event&per_page=100" > "$WORK/ci.json"
 python3 - "$WORK/ci.json" "$name" <<'PY'
import json,sys
r=[x for x in json.load(open(sys.argv[1]))["workflow_runs"] if x["name"]==sys.argv[2]]
assert r and max(r,key=lambda x:x["id"])["conclusion"]=="success", "CI_NAO_APROVADO"
PY
done
for n in intake action logistics renewal; do
 for kind in service timer; do
  if systemctl is-active --quiet "$P-$n.$kind"; then echo SERVICO_JA_ATIVO_BLOQUEADO; exit 1; fi
 done
 [[ $(systemctl show -p WorkingDirectory --value "$P-$n.service") == "$BASE" ]]
done
systemctl is-active --quiet "$P-receiver.service"
systemctl is-active --quiet "$P-courier.service"
# Do not log receipts or change the database logging policy.
sql <<'SQL'
BEGIN READ ONLY;
DO $check$
BEGIN
 IF NOT EXISTS(SELECT 1 FROM pitacco_private.food99_production_pilot WHERE store_id='8732707e-e0e4-47af-b930-3e7d2d9042b9')
 OR EXISTS(SELECT 1 FROM pitacco_private.food99_production_pilot WHERE enabled OR actions_enabled OR print_enabled OR delivery_enabled OR own_logistics_enabled OR partner_status_enabled)
 OR EXISTS(SELECT 1 FROM pitacco_private.food99_production_admissions)
 OR EXISTS(SELECT 1 FROM pitacco_private.food99_production_actions)
 OR EXISTS(SELECT 1 FROM pitacco_private.food99_production_own_journal)
 THEN RAISE EXCEPTION 'PILOTO_NAO_VAZIO_OU_JA_ATIVO'; END IF;
 IF pitacco_private.control_store_order_gate('8732707e-e0e4-47af-b930-3e7d2d9042b9'::uuid)->>'orders_blocked' IS DISTINCT FROM 'false'
 OR pitacco_private.control_store_order_gate('8732707e-e0e4-47af-b930-3e7d2d9042b9'::uuid)->>'plan_access' IS DISTINCT FROM 'ready'
 THEN RAISE EXCEPTION 'LOJA_NAO_LIBERADA_SEM_ALTERAR_PLANO'; END IF;
END $check$;
ROLLBACK;
SQL
[[ $(sql <<'SQL'
SELECT $1::text
\bind 'safe_probe'
\g
SQL
) == safe_probe ]]
# Check administrator session bootstrap on the real socket without PII.
# Expose only this synthetic diagnostic; real receipt errors stay private.
docker exec -i -e 'PGOPTIONS=-c statement_timeout=8000 -c lock_timeout=2000 -c log_statement=ddl -c log_min_duration_statement=-1 -c log_min_duration_sample=-1 -c log_parameter_max_length=0 -c log_parameter_max_length_on_error=0 -c log_error_verbosity=terse -c pgaudit.log=none -c auto_explain.log_min_duration=-1' supabase-db psql -X -w -qAt -U supabase_admin -d postgres -v ON_ERROR_STOP=1 <<'SQL'
SET SESSION AUTHORIZATION postgres;
SELECT session_user,current_user,current_setting('log_parameter_max_length'),current_setting('log_parameter_max_length_on_error');
SQL
mkdir "$WORK/new"
cp "$BASE"/*.py "$WORK/new/"
while read -r hash file; do
 gh api "repos/$REPO/contents/infra/99food-production/$file?ref=$REF" --jq '.content' | base64 -d > "$WORK/new/$file"
 [[ $(git hash-object "$WORK/new/$file") == "$hash" ]]
done <<'MANIFEST'
9ff91dfdf896eda49d48526a287c42fb7621b402 receiver.py
aa35b26cc8eacd08cd15de9d087718ae7139c6ac receiver_service.py
52935a50eb02e866a5b6c721a4d5211de00a5731 inbox.py
8d217ef86234aaa1b550bcc0a51f345a92377210 intake_worker.py
bd296ab666b7d7261620381380ec33d6d5c1c6c6 test_receiver.py
d481943a16a6fbd96790bec32b1d2af36502e7ff test_intake_worker.py
d67491274292195006b7d7d6c74bea19d0836596 database_adapter.py
4636eca1dd085b49238ce231d57a1ceb900b9c74 test_database_adapter.py
MANIFEST
(cd "$WORK/new"; PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s . -p 'test_*.py' -q)
# Exact read-only production shop check and query compatibility on real schema.
(cd "$WORK/new"; PYTHONDONTWRITEBYTECODE=1 python3 - <<'PY'
from database_adapter import Database
from provider_reader import ProductionReader
from token_reader import read_token
from token_renewal_host import HostRenewal
from event_codec import host_codec
from inbox import Inbox
from pathlib import Path
import time
db=Database()
assert db.admission_privacy_ready(), 'POLITICA_DE_LOG_DA_CONEXAO_PRIVADA_NAO_CONFIRMADA'
print('PRIVACIDADE_SESSAO_99FOOD_OK_SEM_ALTERAR_LOG_GLOBAL')
assert db.preflight()=={"enabled":False,"orders_blocked":"false","plan_access":"ready"}
assert db.admission_enabled() is False
assert db.next_action() is None
assert db.next_own_logistics() is None
dummy="00000000-0000-4000-8000-000000000001"
assert db.load_own_code(dummy,dummy) is None
assert db.load_own_logistics(dummy,dummy,"dispatch") is None
assert db.recover_own_code(dummy,dummy) is None
assert HostRenewal().inspect()["expiry"]>time.time()+3600
assert HostRenewal().pending() is None
ProductionReader(read_token).store()
counts=Inbox(Path("/var/lib/pitacco-99food-production/inbox"),codec=host_codec()).counts()
assert counts=={"pending":0,"review":0,"done":0}
print("BANCO_CREDENCIAL_LOJA_FILA_OK")
PY
)
probe(){
 local url=$1 expected=$2 body=$3 code
 for i in $(seq 1 12); do
  code=$(curl -sS --max-time 4 -o "$WORK/probe.json" -w '%{http_code}' \
   -H 'Content-Type: application/json' -H 'Origin: https://entregador.pitacco.com.br' \
   -H 'didi-header-sign: 00000000000000000000000000000000' \
   --data-binary "$body" "$url" 2>/dev/null) || true
  [[ "$code" != "$expected" ]] || return 0
  sleep .5
 done
 echo "ROTA_NAO_CONFIRMADA_HTTP=$code";return 1
}
probe https://api.pitacco.com.br/99food/production 503 '{}'
probe https://pitacco.com.br/api/integrations/webhooks/99food/production 503 '{}'
probe https://api.pitacco.com.br/99food/production/courier 503 '{}'
curl -fsS --max-time 10 https://entregador.pitacco.com.br/99food-courier-routing.mjs > "$WORK/courier.mjs"
grep -qF 'https://api.pitacco.com.br/99food/production/courier' "$WORK/courier.mjs"
BACKUP=$(mktemp -d "$ROOT/99food-activation-backup-XXXXXX")
for f in receiver.py receiver_service.py inbox.py intake_worker.py test_receiver.py test_intake_worker.py database_adapter.py test_database_adapter.py; do
 cp -a "$BASE/$f" "$BACKUP/$f"
 install -o root -g root -m 0600 "$WORK/new/$f" "$BASE/.$f.next"
 mv "$BASE/.$f.next" "$BASE/$f"
done
# Start only the isolated production services. The receiver is still disabled.
for name in receiver courier logistics renewal; do
 dir="/etc/systemd/system/$P-$name.service.d"
 [[ ! -e "$dir/95-continuous.conf" && ! -L "$dir/95-continuous.conf" ]]
 install -d -m 0755 "$dir"
done
for name in courier logistics renewal; do
 upper=$(printf '%s' "$name" | tr '[:lower:]' '[:upper:]')
 printf '[Service]\nEnvironment=PITACCO_99FOOD_PRODUCTION_%s_ENABLED=true\n' "$upper" > "$WORK/$name.conf"
 install -m 0644 "$WORK/$name.conf" "/etc/systemd/system/$P-$name.service.d/95-continuous.conf"
done
systemctl daemon-reload
STARTED=1
systemctl restart "$P-courier.service"
probe https://api.pitacco.com.br/99food/production/courier 401 '{"delivery_id":"00000000-0000-4000-8000-000000000001","operation":"status"}'
for name in intake action logistics renewal; do
 systemctl enable --now "$P-$name.timer"
 systemctl is-active --quiet "$P-$name.timer"
done
# Atomic scope-specific cutover; existing automatic acceptance and print
# configuration is untouched. No admission of historical callbacks.
CUTOVER=$(date +%s)
sql <<SQL
BEGIN;
SET LOCAL lock_timeout='2s';
SET LOCAL statement_timeout='10s';
DO \$check\$
BEGIN
 IF EXISTS(SELECT 1 FROM pitacco_private.food99_production_admissions)
 OR EXISTS(SELECT 1 FROM pitacco_private.food99_production_actions)
 OR pitacco_private.control_store_order_gate('$S'::uuid)->>'orders_blocked' IS DISTINCT FROM 'false'
 OR pitacco_private.control_store_order_gate('$S'::uuid)->>'plan_access' IS DISTINCT FROM 'ready'
 THEN RAISE EXCEPTION 'CUTOVER_BLOQUEADO'; END IF;
 UPDATE pitacco_private.food99_production_pilot
 SET enabled=true,actions_enabled=true,print_enabled=true,delivery_enabled=true,
 own_logistics_enabled=true,partner_status_enabled=false,cutover_at=to_timestamp($CUTOVER)
 WHERE store_id='$S' AND NOT enabled;
 IF NOT FOUND THEN RAISE EXCEPTION 'CUTOVER_NAO_CONFIRMADO'; END IF;
END \$check\$;
COMMIT;
SQL
GATES=1
cat > "$WORK/receiver.conf" <<UNIT
[Service]
WorkingDirectory=$BASE
ExecStart=
ExecStart=/usr/bin/python3 $BASE/receiver_service.py
Environment=PITACCO_99FOOD_PRODUCTION_RECEIVER_ENABLED=true
Environment=PITACCO_99FOOD_PRODUCTION_CUTOVER=$CUTOVER
UNIT
install -m 0644 "$WORK/receiver.conf" "/etc/systemd/system/$P-receiver.service.d/95-continuous.conf"
systemctl daemon-reload
LIVE=1
systemctl restart "$P-receiver.service"
# Invalid signature must be denied; no synthetic valid order/ACK.
probe https://api.pitacco.com.br/99food/production 403 '{}'
probe https://pitacco.com.br/api/integrations/webhooks/99food/production 403 '{}'
systemctl enable "$P-receiver.service"
systemctl add-wants multi-user.target "$P-courier.service"
DONE=1
echo "99FOOD_RECEPCAO_CONTINUA_ATIVA_CORTE=$CUTOVER"
echo "SOMENTE_ACAI_DO_LINHO_ENTREGA_PROPRIA_COMPATIVEL"
echo "SEM_LIMITE_DE_PEDIDOS_SEM_MUDAR_PLANO"
echo "PEDIDOS_NAO_COMPATIVEIS_REVISAR_NO_APP_OFICIAL"
echo "CONFIRMACAO_REAL_AINDA_NECESSARIA"
