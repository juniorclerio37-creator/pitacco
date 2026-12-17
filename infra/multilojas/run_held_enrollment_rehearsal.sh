#!/usr/bin/env bash
# Single operator-run rehearsal. No installation, no active service restart,
# no actual provider request. Any mismatch stops the corresponding test.
set -Eeuo pipefail
umask 077
BASE=/root/pitacco-multilojas-qbF6C8
REPO=juniorclerio37-creator/pitacco
REV=e605a3a9ec791b7422623f926d278397b3e3e455
HOST=/opt/pitacco-99food-production/v4
test -s "$BASE/roles-v3.sql"
test -s "$BASE/catalogo.sql"
DIR=$(mktemp -d "$BASE/held-enrollment-XXXXXX")
cd "$DIR"
C="pitacco-multilojas-enrollment-${BASHPID}"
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
fetch stage3d_held_enrollment_rehearsal.sql 96dfc095feaf0d148b60bcae9a43aba5fb0927e1
fetch stage3d_credential_stage.py 0fe0eefda322f08299fb5ecda69f97c65491f6ca
echo "PACOTES_PREPARACAO_VERIFICADOS"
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
FASE=ENROLLMENT
# The three production-equivalent holds are never removed, even in the clone.
{
 echo "BEGIN;"
 echo "SET LOCAL pitacco.multilojas_rehearsal='isolated';"
 echo "SET LOCAL plpgsql.check_asserts=on;"
 cat stage3d_held_enrollment_rehearsal.sql
 echo "ROLLBACK;"
} | db > enrollment.log 2>&1 || { tail -n 25 enrollment.log; exit 1; }
grep -E 'CONTA_|ENROLLMENTS_OK|ROLLBACK' enrollment.log
db <<'SQL'
SET plpgsql.check_asserts=on;
DO $$
BEGIN
 ASSERT NOT EXISTS(SELECT 1 FROM pitacco_private.marketplace_connections_v2);
 ASSERT NOT EXISTS(SELECT 1 FROM pitacco_private.marketplace_99food_runtime_v2);
 ASSERT (SELECT count(*)=3 FROM pg_constraint WHERE conname='multilojas_stage2_hold' AND convalidated);
END $$;
SQL
echo "ROLLBACK_E_HOLDS_CONFIRMADOS"
FASE=COFRES
python3 -B stage3d_credential_stage.py --selftest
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
echo "PENDENTE: VINCULO_CREDENCIAIS_REAIS_ROTEAMENTO_WORKERS_EDGE_IFOOD_WINDOWS_PUBLICACAO_HOMOLOGACAO"
FASE=CONCLUIDO
echo "PREPARACAO_CONTAS_COFRES_ENSAIO_OK"
echo "PRODUCAO_PRESERVADA"
