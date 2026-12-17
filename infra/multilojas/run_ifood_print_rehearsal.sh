#!/usr/bin/env bash
# Single operator-run rehearsal. No installation, no active service restart,
# no actual provider request. Any mismatch stops the corresponding test.
set -Eeuo pipefail
umask 077
BASE=/root/pitacco-multilojas-qbF6C8
REPO=juniorclerio37-creator/pitacco
REV=cdd6837042bd53df847ac90f93295f90bae4ab19
HOST=/opt/pitacco-99food-production/v4
test -s "$BASE/roles-v3.sql"
test -s "$BASE/catalogo.sql"
DIR=$(mktemp -d "$BASE/ifood-print-XXXXXX")
cd "$DIR"
C="pitacco-multilojas-ifood-print-${BASHPID}"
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
fetch stage3c_live_ifood_print_rehearsal.sql 960759cc9b2213c10981f65567454378efb0b986
fetch stage3c_live_ifood_fixture.sql 80359d5777dc772698499cad29c52bfa4b25614f
fetch stage3c_live_print_fixture.sql 005f8f686df432624ee58ac8b2e9f089ebd91a2f
echo "PACOTES_IFOOD_IMPRESSAO_VERIFICADOS"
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
 cat stage3b_live_scope_rehearsal.sql stage3b_live_admission_rehearsal.sql stage3b_live_finance_rehearsal.sql stage3b_live_cancel_auto_rehearsal.sql stage3c_live_ifood_print_rehearsal.sql
} | db -1 -f - > patch.log 2>&1
grep -E 'MULTILOJAS_3B|IFOOD_LIVE_SCOPE|LIVE_IFOOD_BODY_PRESERVED' patch.log
FASE=REGRESSAO_BANCO
run_sql(){
 local file="$1" label="$2"
 local log="$label.log"
 echo "=== $label ==="
 if { echo "BEGIN;"; echo "SET LOCAL pitacco.multilojas_rehearsal='isolated';"; cat "$file"; echo "ROLLBACK;"; } | db > "$log" 2>&1; then
  grep -E 'CONTA_|IFOOD_CONTROLE_LIBERACAO_CLONE_OK|ADMISSIONS_OK|SCENARIOS_OK|ROLLBACK' "$log" || true
  echo "$label: APROVADO"
 else
  grep -E 'NOTICE:|ERROR:|CONTEXT:|DETAIL:' "$log" | tail -n 20 || true
  echo "$label: FALHOU"
  FALHAS=$((FALHAS+1))
 fi
}
run_sql stage3c_live_ifood_fixture.sql IFOOD_AUTORIZACAO_RECEBIMENTO_MARCA
run_sql stage3c_live_print_fixture.sql IMPRESSAO_REIMPRESSAO_99FOOD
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
echo "PENDENTE: EDGE_IFOOD_CREDENCIAIS_REAIS_ROTEAMENTO_IMPRESSAO_FISICA_DEMAIS_WORKERS_DEPLOY_HOMOLOGACAO"
test "$FALHAS" -eq 0
FASE=CONCLUIDO
echo "ENSAIOS_IFOOD_IMPRESSAO_OK"
echo "PRODUCAO_PRESERVADA"
