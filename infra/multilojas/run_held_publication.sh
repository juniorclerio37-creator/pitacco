#!/usr/bin/env bash
# Install only held SQL + isolated code and dormant unit files after a fresh clone.
# Never remove holds, start timers, change legacy receiver/Edge files or use provider credentials.
set -Eeuo pipefail
umask 077
test "$(id -u)" = 0
test "${1:-}" = publish-held
BASE=/root/pitacco-multilojas-qbF6C8
REPO=juniorclerio37-creator/pitacco
SOURCE_REV=d87c218623c031442939834d657a81e76aa4d8ca
GEN=$(cd "$(dirname "$0")" && pwd)/build_held_publication.py
test -s "$GEN"
test -s "$BASE/roles-v3.sql"
test -s "$BASE/catalogo.sql"
DIR=$(mktemp -d "$BASE/held-publication-XXXXXX")
C="pitacco-multilojas-held-$BASHPID"
CREATED=0
FASE=PREPARACAO
COMMITTED=0
cleanup(){
 rc=$?
 if [ "$rc" != 0 ]; then
  for f in "$DIR"/restore.log "$DIR"/patch.log "$DIR"/fixture-*.log "$DIR"/production.log; do
   if [ -f "$f" ]; then grep -E 'ERROR:|CONTEXT:|DETAIL:' "$f" | tail -n 10 || true; fi
  done
 fi
 if [ "$CREATED" = 1 ]; then docker rm -f "$C" >/dev/null 2>&1 || true; fi
 echo "FASE=$FASE"
 echo "SQL_COMMIT_CONFIRMADO=$COMMITTED"
 echo "LOGS_PRIVADOS=$DIR"
 echo "NENHUMA_CONTA_ATIVADA_NENHUM_SERVICO_REINICIADO"
 echo "RESULTADO=$rc"
}
trap cleanup EXIT
cd "$DIR"
git init -q source-git
git -C source-git -c credential.helper= -c 'credential.helper=!gh auth git-credential' fetch --quiet --depth=1 "https://github.com/$REPO.git" "$SOURCE_REV"
test "$(git -C source-git rev-parse FETCH_HEAD)" = "$SOURCE_REV"
mkdir -m700 source
git -C source-git archive "$SOURCE_REV" | tar -x -C source
M="$DIR/source/infra/multilojas"
W="$DIR/source/infra/99food-production"
python3 -B "$GEN" "$M" > held-publication.sql
test -s held-publication.sql
sha256sum held-publication.sql
echo "MIGRACAO_HELD_GERADA"
FASE=CI
gh run list --repo "$REPO" --commit "$SOURCE_REV" --limit 50 --json name,status,conclusion > ci.json
python3 - ci.json <<'PY'
import json,sys
rows=json.load(open(sys.argv[1]))
required=("99Food production verification","iFood Edge production parity","Pitacco — ensaio SQL com rollback integral")
for n in required:
 r=next((r for r in rows if r["name"]==n),None)
 if not r or r["status"]!="completed" or r["conclusion"]!="success":
  raise SystemExit("CI_HELD_NAO_APROVADO: "+n)
 print("CI_HELD_APROVADO: "+n)
PY
FASE=CLONE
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
DO $$ BEGIN IF NOT EXISTS(SELECT 1 FROM pg_roles WHERE rolname='pgbouncer') THEN CREATE ROLE pgbouncer NOLOGIN; END IF; END $$;
SQL
docker exec -i "$C" pg_restore -h /tmp -U postgres -d postgres --exit-on-error < schema.dump > restore.log 2>&1
db < "$BASE/catalogo.sql" >/dev/null
echo "CLONE_ATUAL_ISOLADO_OK"
FASE=VALIDACAO_MIGRACAO
db -1 -f - < held-publication.sql > patch.log 2>&1
grep 'MULTILOJAS_SHARED_FUNCTIONS_INSTALLED_HELD' patch.log
FASE=REGRESSAO
for f in stage3b_live_admission_fixture.sql stage3b_live_finance_fixture.sql stage3b_live_own_payment_fixture.sql stage3b_live_auto_cancel_fixture.sql stage3b_live_queue_fixture.sql stage3b_live_physical_return_fixture.sql stage3c_live_ifood_fixture.sql stage3c_live_print_fixture.sql; do
 { echo 'BEGIN;'; echo "SET LOCAL pitacco.multilojas_rehearsal='isolated';"; cat "$M/$f"; echo 'ROLLBACK;'; } | db > "fixture-$f.log" 2>&1
 grep -E 'ADMISSIONS_OK|SCENARIOS_OK|ROLLBACK' "fixture-$f.log" || true
 echo "APROVADO: $f"
done
{ echo 'BEGIN;'; echo "SET LOCAL pitacco.multilojas_rehearsal='isolated';"; sed -n '/^DO \$fixture\$/,$p' "$M/stage3d_held_enrollment_rehearsal.sql"; echo 'ROLLBACK;'; } | db > fixture-held.log 2>&1
grep 'THREE_HELD_ENROLLMENTS_OK' fixture-held.log
db <<'SQL'
DO $$ BEGIN
 IF EXISTS(SELECT 1 FROM public.orders)
 OR EXISTS(SELECT 1 FROM pitacco_private.marketplace_connections_v2)
 OR (SELECT count(*) FROM pg_constraint WHERE conname='multilojas_stage2_hold' AND convalidated)<>3
 THEN RAISE EXCEPTION 'CLONE_ROLLBACK_NOT_CONFIRMED'; END IF;
END $$;
SQL
echo "TODOS_ENSAIOS_ISOLADOS_APROVADOS"
FASE=CODIGO_DORMENTE
TARGET=/opt/pitacco-99food-production/multishop
# Do not alter the live v4 path. No files from the installed production vault.
if [ -e "$TARGET" ] || [ -L "$TARGET" ]; then
 test ! -L "$TARGET"
 test "$(cat "$TARGET/.source-revision")" = "$SOURCE_REV"
 diff -qr --exclude=.source-revision --exclude=__pycache__ "$W" "$TARGET" >/dev/null
else
 TMP=$(mktemp -d /opt/pitacco-99food-production/.multishop-XXXXXX)
 cp -a "$W"/. "$TMP"/
 printf '%s\n' "$SOURCE_REV" > "$TMP/.source-revision"
 chown -R root:root "$TMP"
 chmod 700 "$TMP"
 mv -T "$TMP" "$TARGET"
fi
# Copy unit definitions but do not enable, start, or reload systemd.
for f in "$M"/systemd/pitacco-99food-multishop*.service "$M"/systemd/pitacco-99food-multishop*.timer; do
 target="/etc/systemd/system/$(basename "$f")"
 if [ -e "$target" ] || [ -L "$target" ]; then
  test ! -L "$target"; cmp -s "$f" "$target"
 else
  install -o root -g root -m 0644 "$f" "$target"
 fi
done
echo "CODIGO_E_UNIDADES_DORMENTES_INSTALADOS"
FASE=BACKUP_FINAL
docker exec supabase-db pg_dump -U postgres -d postgres --schema-only --no-publications --no-subscriptions --lock-wait-timeout=5s -Fc > before-production.dump
test -s before-production.dump
FASE=SQL_PRODUCAO_HELD
# Atomic DDL. The generated SQL checks the live body fingerprints again.
docker exec -i supabase-db psql -X -U postgres -d postgres -v ON_ERROR_STOP=1 -1 -f - < held-publication.sql > production.log 2>&1
COMMITTED=1
grep 'MULTILOJAS_SHARED_FUNCTIONS_INSTALLED_HELD' production.log
FASE=CONFERENCIA
docker exec -i supabase-db psql -X -U postgres -d postgres -v ON_ERROR_STOP=1 <<'SQL'
BEGIN READ ONLY;
SELECT count(*) AS holds_validados FROM pg_constraint WHERE conname='multilojas_stage2_hold' AND convalidated;
SELECT count(*) AS novas_conexoes FROM pitacco_private.marketplace_connections_v2;
SELECT to_regprocedure('pitacco_private.marketplace_99food_prepare_held_v2(uuid,uuid,text,text,text,text)') IS NOT NULL AS preparacao_instalada;
SELECT to_regprocedure('pitacco_private.marketplace_99food_shared_action_gate_v2(uuid)') IS NOT NULL AS acoes_compartilhadas_instaladas;
ROLLBACK;
SQL
systemctl is-active pitacco-99food-production-receiver.service
systemctl is-active pitacco-99food-production-intake.timer
echo "PUBLICACAO_HELD_CONCLUIDA"
echo "AINDA_PENDENTE_ATIVACAO_AUTORIZADA_E_HOMOLOGACAO_REAL"
FASE=CONCLUIDO
