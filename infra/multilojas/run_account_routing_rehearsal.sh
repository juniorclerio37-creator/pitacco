#!/usr/bin/env bash
# Single operator-run rehearsal. No installation, no active service restart,
# no actual provider request. Any mismatch stops the corresponding test.
set -Eeuo pipefail
umask 077
BASE=/root/pitacco-multilojas-qbF6C8
REPO=juniorclerio37-creator/pitacco
REV=c8b3c2dffeea3dd7a175b6fd96536018ec77d530
HOST=/opt/pitacco-99food-production/v4
test -s "$BASE/roles-v3.sql"
test -s "$BASE/catalogo.sql"
DIR=$(mktemp -d "$BASE/routing-XXXXXX")
cd "$DIR"
C="pitacco-multilojas-routing-${BASHPID}"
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
 local path="$1" hash="$2"
 local file="${path##*/}"
 gh api "repos/$REPO/contents/$path?ref=$REV" --jq '.content' | base64 -d > "$file"
 test "$(git hash-object "$file")" = "$hash"
}
fetch infra/multilojas/stage3d_held_enrollment_rehearsal.sql 96dfc095feaf0d148b60bcae9a43aba5fb0927e1
fetch infra/multilojas/stage3d_credential_stage.py 0fe0eefda322f08299fb5ecda69f97c65491f6ca
fetch infra/multilojas/stage3e_account_coordinator.py 6e95d48feef1f1674cb9e82685c08ab5e36da044
fetch infra/multilojas/stage3e_account_coordinator_test.py 3ff08ed052cecf4bdf05fd3b954ae506cf1dff49
fetch infra/99food-production/verify_event.py 0875cd16bc1cd748e529167f69d4d0618d8e728e
fetch infra/99food-production/shop_scope.py ba96fd1ef4e8fab151607e3d94490edad36859ab
fetch infra/99food-production/inbox.py 64f6e0b4fcd63dddef8e5ee88ed6995cffc5ec8c
fetch infra/99food-production/event_codec.py 5f2a9bdffb64b772f0919a8881abf04fae85beac
fetch infra/99food-production/multishop_inbox.py e51ebd72f24d47312810fd66d1f42bc9cfad9afc
echo "PACOTES_ROTEAMENTO_VERIFICADOS"
FASE=CLONE
# Fresh schema-only export: fail rather than using an outdated live baseline.
docker exec supabase-db pg_dump -U postgres -d postgres --schema-only --no-publications --no-subscriptions --lock-wait-timeout=5s -Fc > schema.dump
test -s schema.dump
IMAGE=$(docker inspect -f '{{.Image}}' supabase-db)
PRELOAD=$(docker exec supabase-db psql -X -U postgres -d postgres -Atc "SHOW shared_preload_libraries;")
docker run -d --name "$C" --label pitacco.rehearsal=stage3e-routing --network none --cpus=1 --memory=1g --user postgres -e PRELOAD="$PRELOAD" --entrypoint /bin/sh "$IMAGE" -c '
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
FASE=COORDENADOR
{
 echo "BEGIN;"
 echo "SET LOCAL pitacco.multilojas_rehearsal='isolated';"
 # Load only the already approved function and guard, not its previous fixture.
 sed '/^DO \$fixture\$/,$d' stage3d_held_enrollment_rehearsal.sql
 echo "COMMIT;"
} | db > patch.log 2>&1
db <<'SQL'
DO $seed$
DECLARE s uuid:=gen_random_uuid(); i integer;
BEGIN
 INSERT INTO public.stores(id,name) VALUES(s,'Synthetic routing');
 FOR i IN 1..3 LOOP
  INSERT INTO pitacco_private.marketplace_connections_v2(store_id,provider,environment,external_shop_id,slot)
  VALUES(s,'99food','production',(9000000000000090000+i)::text,i);
 END LOOP;
END $seed$;
SQL
python3 -B stage3e_account_coordinator_test.py "$C"
echo "DADOS_SINTETICOS_DESCARTADOS_AO_REMOVER_CLONE"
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
echo "PENDENTE: AUTORIZACOES_REAIS_INTEGRACAO_RECEIVER_WORKERS_EDGE_IFOOD_WINDOWS_PUBLICACAO_HOMOLOGACAO"
FASE=CONCLUIDO
echo "ETAPA_3E_COORDENADOR_ROTEAMENTO_ENSAIO_OK"
echo "PRODUCAO_PRESERVADA"
