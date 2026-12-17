#!/usr/bin/env bash
# Switch only the receiver and courier entry points. Legacy queues/workers stay intact.
set -Eeuo pipefail
umask 077
test "$(id -u)" = 0
BASE=/root/pitacco-multilojas-qbF6C8
TARGET=/opt/pitacco-99food-production/multishop
DIR=$(mktemp -d "$BASE/endpoints-XXXXXX")
R=pitacco-99food-production-receiver.service
C=pitacco-99food-production-courier.service
RP="/etc/systemd/system/$R.d/zzzz-pitacco-multishop-endpoint.conf"
CP="/etc/systemd/system/$C.d/zzzz-pitacco-multishop-endpoint.conf"
FASE=PRECHECK
R_CHANGED=0
C_CHANGED=0
R_RESTARTED=0
C_RESTARTED=0
cleanup(){
 rc=$?
 trap - EXIT
 if [ "$rc" != 0 ]; then
  if [ "$R_CHANGED" = 1 ]; then rm -f "$RP"; fi
  if [ "$C_CHANGED" = 1 ]; then rm -f "$CP"; fi
  if [ "$R_CHANGED" = 1 ] || [ "$C_CHANGED" = 1 ]; then
   systemctl daemon-reload || true
   restore=0
   if [ "$R_RESTARTED" = 1 ]; then systemctl restart "$R" || restore=1; fi
   if [ "$C_RESTARTED" = 1 ]; then systemctl restart "$C" || restore=1; fi
   if [ "$restore" = 0 ] && systemctl is-active --quiet "$R" && systemctl is-active --quiet "$C"; then
    echo ENDPOINTS_LEGADOS_RESTAURADOS
   else echo RESTAURACAO_REQUER_VERIFICACAO_IMEDIATA; fi
  fi
 fi
 echo "FASE=$FASE"
 echo "LOGS_PRIVADOS=$DIR"
 echo "RESULTADO=$rc"
 exit "$rc"
}
trap cleanup EXIT
test "$(cat "$TARGET/.source-revision")" = d87c218623c031442939834d657a81e76aa4d8ca
test "$(git hash-object "$TARGET/receiver.py")" = dc16fca29d4c063bdaa74e7a381fd1aa25c92ae8
test "$(git hash-object "$TARGET/receiver_service.py")" = 8b8ef9e2c89e016040f33566868744a30b1d1e38
test "$(git hash-object "$TARGET/multishop_receiver_host.py")" = 3d92a41481e5d22d92c924c098528c91f0163699
test "$(git hash-object "$TARGET/multishop_ingress.py")" = 633cbcad8c6b9f4592b8128da5c7deb4fba626f2
echo CODIGO_RECEPTOR_INSTALADO_CONFIRMADO

test ! -e "$RP" && test ! -L "$RP" && test ! -e "$CP" && test ! -L "$CP"
for unit in "$R" "$C"; do
 systemctl is-active --quiet "$unit"
 test "$(systemctl show "$unit" -p User --value)" = root
done
systemctl show "$R" -p ExecStart --value | grep -q '/opt/pitacco-99food-production/v4/receiver_service.py'
systemctl show "$C" -p ExecStart --value | grep -q '/opt/pitacco-99food-production/v4/courier_service.py'
for unit in pitacco-99food-multishop-ingress.service pitacco-99food-multishop-manifest-sync.timer pitacco-99food-multishop-scheduler.timer; do
 systemctl is-active --quiet "$unit"
done
test -S /run/pitacco-99food-multishop/ingress.sock
# Abort before changing anything if the new runtime is in use or an active delivery exists.
check_db(){
 docker exec -i supabase-db psql -X -U postgres -d postgres -v ON_ERROR_STOP=1 <<'SQL'
BEGIN READ ONLY;
DO $$ BEGIN
 IF (SELECT count(*) FROM pg_constraint WHERE conname='multilojas_stage2_hold' AND convalidated)<>3
 OR pitacco_private.marketplace_99food_runtime_registry_v2() IS DISTINCT FROM '[]'::jsonb
 THEN RAISE EXCEPTION 'HELD_EMPTY_RUNTIME_REQUIRED'; END IF;
 IF EXISTS(SELECT 1 FROM public.deliveries WHERE source='99food'
 AND status NOT IN ('entregue','cancelada'))
 THEN RAISE EXCEPTION 'AGUARDE_FINALIZACAO_DAS_ENTREGAS_99FOOD'; END IF;
END $$;
ROLLBACK;
SQL
}
check_db
(cd "$TARGET" && python3 -B -m unittest -q test_multishop_host_routes test_multishop_ingress test_courier_api test_courier_code_adapter) >"$DIR/tests.log" 2>&1
echo TESTES_ENDPOINTS_OK
# Smoke requests are unsigned or synthetic; never send a valid provider mutation.
http(){ curl --max-time 15 -sS -o /dev/null -w '%{http_code}' "$@"; }
legacy_probe(){ test "$(http -X POST -d '{}' http://127.0.0.1:18796/99food/production)" = 403; }
courier_probe(){ test "$(http -X POST -H 'Origin: https://app.pitacco.com.br' -H 'Content-Type: application/json' -d '{"delivery_id":"00000000-0000-4000-8000-000000000001","operation":"status"}' http://127.0.0.1:18797/99food/production/courier)" = 401; }
PUBLIC_URL=https://api.pitacco.com.br/99food/production
public_probe(){
 test "$(curl --max-time 15 -sS -w '%{http_code}' -X POST -d '{}' "$PUBLIC_URL")" = '{"errno":1,"errmsg":"invalid signature"}403'
}
legacy_probe
courier_probe
public_probe
echo ROTAS_ATUAIS_CONFIRMADAS
check_db
FASE=RECEPTOR
install -d -m0755 "$(dirname "$RP")" "$(dirname "$CP")"
cat >"$DIR/receiver.conf" <<'EOF'
[Service]
WorkingDirectory=/opt/pitacco-99food-production/multishop
ExecStart=
ExecStart=/usr/bin/python3 -B /opt/pitacco-99food-production/multishop/receiver_service.py
Environment=PITACCO_99FOOD_MULTISHOP_RECEIVER_ENABLED=true
Environment=PITACCO_99FOOD_MULTISHOP_DYNAMIC_INGRESS=true
EOF
cat >"$DIR/courier.conf" <<'EOF'
[Service]
WorkingDirectory=/opt/pitacco-99food-production/multishop
ExecStart=
ExecStart=/usr/bin/python3 -B /opt/pitacco-99food-production/multishop/courier_service.py
Environment=PITACCO_99FOOD_MULTISHOP_COURIER_ENABLED=true
EOF
R_CHANGED=1
install -o root -g root -m0644 "$DIR/receiver.conf" "$RP"
systemctl daemon-reload
FASE=RECEPTOR_EXECSTART_EFETIVO
systemctl show "$R" -p ExecStart --value | grep -Fq "$TARGET/receiver_service.py"
echo RECEPTOR_EXECSTART_MULTILOJAS_CONFIRMADO
R_RESTARTED=1
systemctl restart "$R"
for i in $(seq 1 20); do if legacy_probe 2>/dev/null; then break; fi; sleep 1; done
systemctl is-active --quiet "$R"
FASE=RECEPTOR_PROCESSO_E_FLAGS
python3 - "$(systemctl show "$R" -p MainPID --value)" "$TARGET/receiver_service.py" PITACCO_99FOOD_MULTISHOP_RECEIVER_ENABLED PITACCO_99FOOD_MULTISHOP_DYNAMIC_INGRESS <<'PY_CHECK'
from pathlib import Path
import sys
pid,expected,*flags=sys.argv[1:]
p=Path("/proc")/pid
args=(p/"cmdline").read_bytes().split(b"\0")
env=dict(x.split(b"=",1) for x in (p/"environ").read_bytes().split(b"\0") if b"=" in x)
print("RECEPTOR_PROCESSO_MULTILOJAS="+str(expected.encode() in args))
for name in flags:
    print(name+"="+str(env.get(name.encode())==b"true"))
assert expected.encode() in args and all(env.get(k.encode())==b"true" for k in flags)
PY_CHECK
echo RECEPTOR_DINAMICO_INICIADO
FASE=RECEPTOR_SMOKE_LOCAL_LEGADO
legacy_probe
echo RECEPTOR_LOCAL_ASSINATURA_OK
FASE=RECEPTOR_SMOKE_PUBLICO_LEGADO
public_probe
echo RECEPTOR_PUBLICO_ASSINATURA_OK
# Valid-shaped but unknown identity must not receive HTTP 200.
fake='{"app_id":"9000000000000080000","app_shop_id":"synthetic-idle-smoke","type":"orderNew","timestamp":1797157691,"data":{"order_id":"123456"}}'
FASE=RECEPTOR_SMOKE_LOCAL_DINAMICO
CODE=$(http -X POST -H 'didi-header-sign: 00000000000000000000000000000000' -d "$fake" http://127.0.0.1:18796/99food/production)
echo "HTTP_DINAMICO_LOCAL=$CODE"
test "$CODE" = 503
FASE=RECEPTOR_SMOKE_PUBLICO_DINAMICO
CODE=$(http -X POST -H 'didi-header-sign: 00000000000000000000000000000000' -d "$fake" "$PUBLIC_URL")
echo "HTTP_DINAMICO_PUBLICO=$CODE"
# Cloudflare can replace an upstream 503 body. Require the status and
# prove the unchanged public legacy route returns the application JSON.
test "$CODE" = 503
public_probe
echo RECEPCAO_DINAMICA_PUBLICA_ATIVA_SEM_ACK_INDEVIDO
FASE=COURIER
check_db
C_CHANGED=1
install -o root -g root -m0644 "$DIR/courier.conf" "$CP"
systemctl daemon-reload
FASE=COURIER_EXECSTART_EFETIVO
systemctl show "$C" -p ExecStart --value | grep -Fq "$TARGET/courier_service.py"
C_RESTARTED=1
systemctl restart "$C"
for i in $(seq 1 20); do if courier_probe 2>/dev/null; then break; fi; sleep 1; done
systemctl is-active --quiet "$C"
FASE=COURIER_PROCESSO_E_FLAGS
python3 - "$(systemctl show "$C" -p MainPID --value)" "$TARGET/courier_service.py" <<'PY_CHECK'
from pathlib import Path
import sys
p=Path("/proc")/sys.argv[1]
args=(p/"cmdline").read_bytes().split(b"\0")
env=dict(x.split(b"=",1) for x in (p/"environ").read_bytes().split(b"\0") if b"=" in x)
assert sys.argv[2].encode() in args and env.get(b"PITACCO_99FOOD_MULTISHOP_COURIER_ENABLED")==b"true"
print("COURIER_PROCESSO_MULTILOJAS_CONFIRMADO")
PY_CHECK
courier_probe
legacy_probe
public_probe
check_db
systemctl is-active "$R" "$C" pitacco-99food-production-intake.timer pitacco-99food-multishop-ingress.service
echo COURIER_ROTEAMENTO_ATIVO_AUTH_OBRIGATORIA
echo ENDPOINTS_PUBLICOS_MULTILOJAS_ATIVOS
echo PENDENTE_EDGE_POLITICA_AUTOMATICA_HOMOLOGACAO_REAL
FASE=CONCLUIDO
