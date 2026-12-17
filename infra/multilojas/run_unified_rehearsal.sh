#!/usr/bin/env bash
# Single operator-run rehearsal. No installation, no active service restart,
# no actual provider request. Any mismatch stops the corresponding test.
set -Eeuo pipefail
umask 077
BASE=/root/pitacco-multilojas-qbF6C8
REPO=juniorclerio37-creator/pitacco
REV=7f7df0b423297da7e2220edde10eb5c556269102
HOST=/opt/pitacco-99food-production/v4
test -s "$BASE/roles-v3.sql"
test -s "$BASE/catalogo.sql"
DIR=$(mktemp -d "$BASE/unificado-XXXXXX")
cd "$DIR"
C="pitacco-multilojas-unified-$$"
CREATED=0
FALHAS=0
FASE=PREPARACAO
cleanup(){
 RC=$?
 if [ "$RC" -ne 0 ]; then
  for LOG in restore.log patch.log; do
   if [ -f "$LOG" ]; then grep -E 'ERROR:|CONTEXT:|DETAIL:' "$LOG" | tail -n 12 || true; fi
  done
 fi
 if [ "$CREATED" = 1 ]; then docker rm -f "$C" >/dev/null 2>&1 || true; fi
 echo "FASE_FINAL: $FASE"
 echo "LOGS_PRIVADOS: $DIR"
 echo "NENHUMA_INSTALACAO_OU_ATIVACAO_EXECUTADA"
 echo "RESULTADO: $RC"
}
trap cleanup EXIT
fetch(){
 local file="$1" hash="$2"
 gh api "repos/$REPO/contents/infra/multilojas/$file?ref=$REV" --jq '.content' | base64 -d > "$file"
 test "$(git hash-object "$file")" = "$hash"
}
fetch stage3b_live_scope_rehearsal.sql 16d65e9a7aa5eb90879a431d3970fcf84964e99c
fetch stage3b_live_admission_rehearsal.sql f4f59fb3d6fca89ef43c0f76bdcccf82376379a4
fetch stage3b_live_finance_rehearsal.sql 77e6c8f5820a81e7421ac574efd6ad690a9423c4
fetch stage3b_live_cancel_auto_rehearsal.sql 49fcf7cfd56a7dceda2b12b077b38cbe372b2b8f
fetch stage3b_live_admission_fixture.sql 8915aca4984bd53dfa8760490928a5d54c2c43ab
fetch stage3b_live_finance_fixture.sql da3033fb1a7e6f8ab307d3d96880023780c7e74d
fetch stage3b_live_own_payment_fixture.sql 1c068279e4e9befacb65fc199e16f624d37786b2
fetch stage3b_live_auto_cancel_fixture.sql eaaa14a573f464a6dc98ffeb2bc963c502edcd77
fetch stage3b_live_queue_fixture.sql aef13ddb0ce93cd7e193ef6fc58197de4214720e
fetch stage3b_live_physical_return_fixture.sql 63a42b155f019467a56986d923ade7d9dbdf3a5e
fetch stage3c_host_intake_rehearsal.py 449e8d99578ea64bbe654883f2270317e25b853d
fetch stage3c_host_operations_rehearsal.py 5490967a7925f7c5f6f8090e74935eacda4ccd74
echo "12_PACOTES_VERIFICADOS_OK"
FASE=CLONE
# Fresh schema-only export: fail rather than using an outdated live baseline.
docker exec supabase-db pg_dump -U postgres -d postgres --schema-only --no-publications --no-subscriptions --lock-wait-timeout=5s -Fc > schema.dump
test -s schema.dump
IMAGE=$(docker inspect -f '{{.Image}}' supabase-db)
PRELOAD=$(docker exec supabase-db psql -X -U postgres -d postgres -Atc "SHOW shared_preload_libraries;")
docker run -d --name "$C" --network none --cpus=1 --memory=1g --user postgres -e PRELOAD="$PRELOAD" --entrypoint /bin/sh "$IMAGE" -c '
 set -eu
 D=$(mktemp -d /tmp/pitacco-db-XXXXXX)
 BIN=$(pg_config --bindir)
 "$BIN/initdb" -D "$D" -U postgres --auth=trust
 exec "$BIN/postgres" -D "$D" -c listen_addresses="" -c unix_socket_directories=/tmp -c shared_preload_libraries="$PRELOAD"
' >/dev/null
CREATED=1
test "$(docker inspect -f '{{.HostConfig.NetworkMode}}' "$C")" = none
for I in $(seq 1 60); do
 docker exec "$C" pg_isready -h /tmp -U postgres >/dev/null 2>&1 && break
 sleep 1
done
db(){ docker exec -i "$C" psql -X -h /tmp -U postgres -d postgres -v ON_ERROR_STOP=1 "$@"; }
db < "$BASE/roles-v3.sql" >/dev/null
db <<'SQL'
DO $$
BEGIN
 IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='pgbouncer') THEN CREATE ROLE pgbouncer NOLOGIN; END IF;
END $$;
SQL
docker exec -i "$C" pg_restore -h /tmp -U postgres -d postgres --exit-on-error < schema.dump > restore.log 2>&1
db < "$BASE/catalogo.sql" >/dev/null
echo "CLONE_ATUAL_ISOLADO_OK"
FASE=PATCHES
{
 echo "SET pitacco.multilojas_rehearsal='isolated';"
 cat stage3b_live_scope_rehearsal.sql stage3b_live_admission_rehearsal.sql stage3b_live_finance_rehearsal.sql stage3b_live_cancel_auto_rehearsal.sql
} | db -1 -f - > patch.log 2>&1
grep 'MULTILOJAS_3B' patch.log
FASE=REGRESSAO_BANCO
run_sql(){
 local file="$1" label="$2"
 local log="$label.log"
 echo "=== $label ==="
 if { echo "BEGIN;"; echo "SET LOCAL pitacco.multilojas_rehearsal='isolated';"; cat "$file"; echo "ROLLBACK;"; } | db > "$log" 2>&1; then
  grep -E 'CONTA_|ADMISSIONS_OK|SCENARIOS_OK|ROLLBACK' "$log" || true
  echo "$label: APROVADO"
 else
  grep -E 'NOTICE:|ERROR:|CONTEXT:|DETAIL:' "$log" | tail -n 20 || true
  echo "$label: FALHOU"
  FALHAS=$((FALHAS+1))
 fi
}
run_sql stage3b_live_admission_fixture.sql ADMISSAO
run_sql stage3b_live_finance_fixture.sql FINANCEIRO_PARCEIRO
run_sql stage3b_live_own_payment_fixture.sql FINANCEIRO_PIN
run_sql stage3b_live_auto_cancel_fixture.sql ACEITE_CANCELAMENTO
run_sql stage3b_live_queue_fixture.sql AGRUPAMENTO_FILA
run_sql stage3b_live_physical_return_fixture.sql ALOCACAO_DEVOLUCAO
db <<'SQL'
SET plpgsql.check_asserts=on;
DO $$
BEGIN
 ASSERT NOT EXISTS(SELECT 1 FROM public.orders);
 ASSERT NOT EXISTS(SELECT 1 FROM public.deliveries);
 ASSERT NOT EXISTS(SELECT 1 FROM pitacco_private.marketplace_connections_v2);
 ASSERT (SELECT count(*)=3 FROM pg_constraint WHERE conname='multilojas_stage2_hold' AND convalidated);
END $$;
SQL
echo "ROLLBACK_BANCO_CONFIRMADO"
FASE=REGRESSAO_HOST
run_host(){
 local file="$1" label="$2"
 echo "=== $label ==="
 if python3 -B "$file" "$HOST" > "$label.log" 2>&1; then
  cat "$label.log"
  echo "$label: APROVADO"
 else
  tail -n 15 "$label.log"
  echo "$label: FALHOU"
  FALHAS=$((FALHAS+1))
 fi
}
run_host stage3c_host_intake_rehearsal.py HOST_RECEPCAO
run_host stage3c_host_operations_rehearsal.py HOST_RENOVACAO_ACOES_LOGISTICA
FASE=INVENTARIO
# Metadata only. No environment, token, credential, raw event or order content.
for CHANNEL in ifood 99food; do
 echo "=== UNIDADES_${CHANNEL^^} ==="
 systemctl list-units --all --type=service --type=timer --plain --no-legend | awk -v c="$CHANNEL" 'tolower($1) ~ c {print $1,$3,$4}'
done
echo "=== CHECK_READ_ONLY_PRODUCAO ==="
docker exec -i supabase-db psql -X -U postgres -d postgres -v ON_ERROR_STOP=1 <<'SQL'
BEGIN READ ONLY;
SELECT count(*) AS holds_validados FROM pg_constraint WHERE conname='multilojas_stage2_hold' AND convalidated;
SELECT count(*) AS novas_conexoes FROM pitacco_private.marketplace_connections_v2;
COMMIT;
SQL
echo "TESTES_COM_FALHA: $FALHAS"
echo "PENDENTE: TRANSPORTE_SQL_REAL_HOST_CREDENCIAIS_ROTEAMENTO_IFOOD_IMPRESSAO_DEPLOY_HOMOLOGACAO"
test "$FALHAS" -eq 0
FASE=CONCLUIDO
echo "ENSAIOS_UNIFICADOS_BANCO_E_HOST_OK"
echo "PRODUCAO_PRESERVADA"
