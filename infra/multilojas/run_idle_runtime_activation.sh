#!/usr/bin/env bash
# Start the new infrastructure only; no new account may run under the three SQL holds.
set -Eeuo pipefail
umask 077
test "$(id -u)" = 0
REV=${1:?exact revision required}
[[ "$REV" =~ ^[0-9a-f]{40}$ ]]
BASE=/root/pitacco-multilojas-qbF6C8
DIR=$(mktemp -d "$BASE/runtime-idle-XXXXXX")
REPO=juniorclerio37-creator/pitacco
TARGET=/opt/pitacco-99food-production/multishop
ROOT=/etc/pitacco/99food-production
FASE=PREPARACAO
STARTED=0
cleanup(){
 rc=$?
 if [ "$rc" != 0 ] && [ "$STARTED" = 1 ]; then
  systemctl disable --now pitacco-99food-multishop-scheduler.timer pitacco-99food-multishop-manifest-sync.timer pitacco-99food-multishop-ingress.service >/dev/null 2>&1 || true
 fi
 echo "FASE=$FASE"
 echo "LOGS_PRIVADOS=$DIR"
 echo "NENHUM_SERVICO_LEGADO_REINICIADO"
 echo "RESULTADO=$rc"
}
trap cleanup EXIT
cd "$DIR"
test "$(cat "$TARGET/.source-revision")" = d87c218623c031442939834d657a81e76aa4d8ca
test "$(stat -c '%u:%a' "$ROOT")" = 0:700
test ! -L "$ROOT"
for unit in pitacco-99food-multishop-ingress.service pitacco-99food-multishop-manifest-sync.timer pitacco-99food-multishop-scheduler.timer; do
 if systemctl is-active --quiet "$unit"; then echo "RUNTIME_JA_INICIADO_REQUER_CONFERENCIA"; exit 1; fi
done
docker exec -i supabase-db psql -X -U postgres -d postgres -v ON_ERROR_STOP=1 <<'SQL'
BEGIN READ ONLY;
DO $$ BEGIN
 IF (SELECT count(*) FROM pg_constraint WHERE conname='multilojas_stage2_hold' AND convalidated)<>3
 OR pitacco_private.marketplace_99food_runtime_registry_v2() IS DISTINCT FROM '[]'::jsonb
 OR to_regprocedure('pitacco_private.marketplace_99food_prepare_held_v2(uuid,uuid,text,text,text,text)') IS NULL
 OR to_regprocedure('pitacco_private.marketplace_99food_shared_action_gate_v2(uuid)') IS NULL
 THEN RAISE EXCEPTION 'HELD_PUBLICATION_REQUIRED';END IF;
END $$;
ROLLBACK;
SQL
git init -q source-git
git -C source-git -c credential.helper= -c 'credential.helper=!gh auth git-credential' fetch --quiet --depth=1 "https://github.com/$REPO.git" "$REV"
test "$(git -C source-git rev-parse FETCH_HEAD)" = "$REV"
mkdir -m700 source
git -C source-git archive "$REV" | tar -x -C source
W="$DIR/source/infra/99food-production"
M="$DIR/source/infra/multilojas"
FASE=TESTES
(cd "$W" && PITACCO_REQUIRE_INGRESS_SOCKET_TESTS=true python3 -B -m unittest -q test_multishop_scheduler test_multishop_ingress test_multishop_manifest_sync test_multishop_runtime test_multishop_host_routes)
echo "COORDENADORES_TESTADOS"
FASE=LEGADO_IDENTIDADE
# Only the existing official read-only token and shop endpoint, no output of credentials.
(cd /opt/pitacco-99food-production/v4 && python3 -B - <<'PY'
from token_reader import read_token
from provider_reader import ProductionReader
try:
 ProductionReader(read_token).store()
except Exception:
 raise SystemExit("LEGACY_SHOP_UNCONFIRMED") from None
print("LOJA_PRINCIPAL_99FOOD_VALIDADA")
PY
)
docker exec -i supabase-db psql -X -U postgres -d postgres -v ON_ERROR_STOP=1 -1 <<'SQL'
SET LOCAL lock_timeout='3s';
SET LOCAL statement_timeout='30s';
SELECT pg_advisory_xact_lock(hashtextextended('pitacco-multilojas-stage1',0));
DO $$
DECLARE r record;
BEGIN
 IF (SELECT count(*) FROM pg_constraint WHERE conname='multilojas_stage2_hold' AND convalidated)<>3
 OR pitacco_private.marketplace_99food_runtime_registry_v2() IS DISTINCT FROM '[]'::jsonb
 THEN RAISE EXCEPTION 'HELD_REQUIRED'; END IF;
 IF EXISTS(SELECT 1 FROM pitacco_private.ifood_merchants WHERE NOT test_only GROUP BY store_id HAVING count(*)>1)
 THEN RAISE EXCEPTION 'MULTIPLE_EXISTING_IFOOD_REQUIRE_EXPLICIT_PRIMARY'; END IF;
 PERFORM pitacco_private.marketplace_import_99food_v2('8732707e-e0e4-47af-b930-3e7d2d9042b9','5764607618813790295','8732707e-e0e4-47af-b930-3e7d2d9042b9','5764608224175853542');
 FOR r IN SELECT DISTINCT store_id FROM pitacco_private.ifood_merchants WHERE NOT test_only LOOP
  PERFORM pitacco_private.marketplace_import_ifood_v2(r.store_id,NULL);
 END LOOP;
 IF pitacco_private.marketplace_99food_runtime_registry_v2() IS DISTINCT FROM '[]'::jsonb
 THEN RAISE EXCEPTION 'UNEXPECTED_SCOPED_ACTIVATION';END IF;
END $$;
SELECT provider,slot,state,count(*) FROM pitacco_private.marketplace_connections_v2 GROUP BY 1,2,3 ORDER BY 1,2;
SQL
echo "VAGAS_LEGADAS_REGISTRADAS_SEM_MIGRAR_PEDIDOS"
FASE=INSTALACAO_ADITIVA
put(){
 local src="$1" target="$2" mode="$3"
 if [ -e "$target" ] || [ -L "$target" ]; then test ! -L "$target"; cmp -s "$src" "$target"; else install -o root -g root -m "$mode" "$src" "$target"; fi
}
put "$W/multishop_scheduler.py" "$TARGET/multishop_scheduler.py" 0600
put "$W/test_multishop_scheduler.py" "$TARGET/test_multishop_scheduler.py" 0600
for file in pitacco-99food-multishop-scheduler.service pitacco-99food-multishop-scheduler.timer pitacco-99food-multishop-renewal@.timer; do
 put "$M/systemd/$file" "/etc/systemd/system/$file" 0644
done
test ! -L "$ROOT/accounts"
install -d -m 0700 -o root -g root "$ROOT/accounts"
if [ -e "$ROOT/multishop-runtime.json" ] || [ -L "$ROOT/multishop-runtime.json" ]; then
 test ! -L "$ROOT/multishop-runtime.json"
 (cd "$TARGET" && python3 -B - <<'PY'
from multishop_runtime import load_manifest
assert load_manifest()=={"version":1,"enabled":True,"accounts":[]}
PY
 )
else
 (cd "$TARGET" && python3 -B - <<'PY'
from multishop_runtime import MANIFEST
from token_renewal_host import atomic_write
atomic_write(MANIFEST,b'{"version":1,"enabled":true,"accounts":[]}')
PY
 )
fi
mkdir -m700 dropins
cat > dropins/ingress.conf <<'EOF'
[Service]
Environment=PITACCO_99FOOD_MULTISHOP_INGRESS_ENABLED=true
Environment=PITACCO_RECEIVER_UID=0
RuntimeDirectory=pitacco-99food-multishop
RuntimeDirectoryMode=0750
EOF
cat > dropins/manifest.conf <<'EOF'
[Service]
Environment=PITACCO_99FOOD_MULTISHOP_MANIFEST_SYNC_ENABLED=true
EOF
cat > dropins/scheduler.conf <<'EOF'
[Service]
Environment=PITACCO_99FOOD_MULTISHOP_SCHEDULER_ENABLED=true
EOF
cat > dropins/worker.conf <<'EOF'
[Service]
Environment=PITACCO_99FOOD_MULTISHOP_WORKERS_ENABLED=true
Environment=PITACCO_99FOOD_MULTISHOP_FINANCE_ENABLED=true
EOF
for item in ingress manifest scheduler worker; do
 case "$item" in
  ingress) unit=pitacco-99food-multishop-ingress.service;;
  manifest) unit=pitacco-99food-multishop-manifest-sync.service;;
  scheduler) unit=pitacco-99food-multishop-scheduler.service;;
  worker) unit=pitacco-99food-multishop@.service;;
 esac
 dir="/etc/systemd/system/$unit.d"
 test ! -L "$dir"
 install -d -m0755 "$dir"
 put "dropins/$item.conf" "$dir/90-multishop-runtime.conf" 0644
done
FASE=ATIVACAO_INFRAESTRUTURA
test "$(systemctl show pitacco-99food-production-receiver.service -p User --value)" = root
systemctl daemon-reload
STARTED=1
systemctl enable --now pitacco-99food-multishop-ingress.service
for i in $(seq 1 20); do test -S /run/pitacco-99food-multishop/ingress.sock && break; sleep 1; done
test -S /run/pitacco-99food-multishop/ingress.sock
systemctl start pitacco-99food-multishop-manifest-sync.service
systemctl start pitacco-99food-multishop-scheduler.service
systemctl enable --now pitacco-99food-multishop-manifest-sync.timer pitacco-99food-multishop-scheduler.timer
FASE=VALIDACAO
(cd "$TARGET" && python3 -B - <<'PY'
import socket,struct,json
from multishop_ingress import SOCKET,UNAVAILABLE
from multishop_runtime import load_manifest
assert load_manifest()=={"version":1,"enabled":True,"accounts":[]}
raw=json.dumps({"app_id":"9000000000000080000","app_shop_id":"synthetic-idle-smoke","type":"orderNew","timestamp":1797157691,"data":{"order_id":"123456"}}).encode()
with socket.socket(socket.AF_UNIX,socket.SOCK_STREAM) as s:
 s.settimeout(5);s.connect(str(SOCKET));s.sendall(struct.pack("!I",len(raw))+b"0"*32+raw)
 assert s.makefile("rb").readline(32)==UNAVAILABLE
print("BROKER_REAL_SEM_ACK_PARA_CONTA_NAO_AUTORIZADA")
PY
)
systemctl is-active pitacco-99food-multishop-ingress.service pitacco-99food-multishop-manifest-sync.timer pitacco-99food-multishop-scheduler.timer
systemctl is-active pitacco-99food-production-receiver.service pitacco-99food-production-courier.service pitacco-99food-production-intake.timer
echo "INFRAESTRUTURA_MULTILOJAS_ATIVA_SEM_CONTAS_NOVAS"
echo "PENDENTE: ROTEAMENTO_PUBLICO_COURIER_POLITICA_DE_ATIVACAO_EDGE_E_HOMOLOGACAO_REAL"
FASE=CONCLUIDO
