#!/usr/bin/env bash
# Publish only the verified Edge delta and verified iFood enrollment policy.
# 99Food authorization and runtime activation remain gated.
set -Eeuo pipefail
umask 077
test "$(id -u)" = 0
BASE=/root/pitacco-multilojas-qbF6C8
REPO=juniorclerio37-creator/pitacco
REV=d87c218623c031442939834d657a81e76aa4d8ca
SQL=$(cd "$(dirname "$0")" && pwd)/stage4_ifood_auto_enrollment.sql
EDGE=/opt/pitacco-supabase/volumes/functions
E=supabase-edge-functions
DIR=$(mktemp -d "$BASE/edge-enrollment-XXXXXX")
C="pitacco-multilojas-edge-$BASHPID"
CREATED=0
EDGE_CHANGED=0
SQL_COMMIT=0
FASE=PRECHECK
cleanup(){
 rc=$?
 trap - EXIT
 if [ "$rc" != 0 ]; then
  for f in "$DIR"/{restore,policy,fixture,production}.log; do
   if [ -f "$f" ]; then grep -E 'ERROR:|CONTEXT:' "$f" | tail -n 8 || true; fi
  done
  if [ "$EDGE_CHANGED" = 1 ] && [ "$SQL_COMMIT" = 0 ]; then
   cp -a "$DIR/handler.before" "$EDGE/ifood-orders/.handler.rollback.$$"
   mv -T "$EDGE/ifood-orders/.handler.rollback.$$" "$EDGE/ifood-orders/handler.mjs"
   if docker restart "$E" >/dev/null && wait_edge && probe_edge; then echo EDGE_ANTIGA_RESTAURADA; else echo EDGE_RESTAURACAO_REQUER_CONFERENCIA; fi
  fi
 fi
 if [ "$CREATED" = 1 ]; then docker rm -f "$C" >/dev/null 2>&1 || true; fi
 echo "FASE=$FASE"
 echo "SQL_COMMIT=$SQL_COMMIT"
 echo "LOGS_PRIVADOS=$DIR"
 echo "RESULTADO=$rc"
 exit "$rc"
}
trap cleanup EXIT
cd "$DIR"
test "$(git hash-object "$SQL")" = 09f516d786eb5961966ff1c474a76213a58bbb54
for unit in pitacco-99food-production-receiver.service pitacco-99food-production-courier.service pitacco-99food-multishop-ingress.service pitacco-99food-multishop-scheduler.timer; do systemctl is-active --quiet "$unit"; done
test "$(docker inspect -f '{{.State.Health.Status}}' "$E")" = healthy
test "$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/home/deno/functions"}}{{.Source}}{{end}}{{end}}' "$E")" = "$EDGE"
check_live(){
 (cd "$EDGE" && sha256sum -c --status "$DIR/edge-live.sha256")
}
cat > edge-live.sha256 <<'EOF'
057eb3553c741fc15838615b281538f006f21f6ea174b69cf100066e3cf516a4  ifood-orders/distributed.mjs
979b9713a865fe1e1746ac4903f06d9727f07afa58dd0801d87e74dfd9edcbb8  ifood-orders/handler.mjs
7856d2e782beec815c411eac925dc0e97308bcbeb2ed5adb10e195843ce8fe18  ifood-orders/index.ts
53909b2a92f4cca95229bf48f570a529b75c305de0a0218afb63b8e2d9d59ccd  ifood-orders/shipping-events.mjs
6c4b000a7f408de1e836bb897900ffe001faa236f039605b866f96470a93c16d  ifood-shipping/index.ts
6e5e0e0cef50aa8a1031c6c76374e03110bc47523c1ad4e6f7f2fba8902e4b18  ifood-shipping/requests.mjs
b1984d790bcb989e13237f922eae1673dbe5468113d36baa1d81e5adaaa4b5a5  _shared/ifood-shipping-vault-runtime.mjs
4493f7b19a19192b2448ac440a99824a880b3c927259b1fdb54ef3f299135aa3  _shared/integration-credential-crypto.mjs
EOF
check_live
echo EDGE_PRODUCAO_BASELINE_OK
git init -q source-git
git -C source-git -c credential.helper= -c 'credential.helper=!gh auth git-credential' fetch --quiet --depth=1 "https://github.com/$REPO.git" "$REV"
test "$(git -C source-git rev-parse FETCH_HEAD)" = "$REV"
mkdir -m700 source
git -C source-git archive "$REV" supabase/functions infra/multilojas | tar -x -C source
F="$DIR/source/supabase/functions"
M="$DIR/source/infra/multilojas"
test "$(git hash-object "$F/ifood-orders/handler.mjs")" = 327ca699f0c02b80a1111979a524eb8d40db11bf
test "$(git hash-object "$F/ifood-orders/live-parity.test.mjs")" = 51e4ddcf127222910c3083c8f8b952c64f7e05fd
# Only the handler is changed. Match each other dependency with production.
while read -r hash path; do
 if [ "$path" != ifood-orders/handler.mjs ]; then test "$(sha256sum "$F/$path" | cut -d' ' -f1)" = "$hash"; fi
done < edge-live.sha256
# CI for this immutable source already passed; repeat Node tests locally if available.
gh run list --repo "$REPO" --commit "$REV" --limit 50 --json name,status,conclusion >ci.json
python3 - <<'PY'
import json
r=json.load(open("ci.json"))
for n in ("iFood Edge production parity","Pitacco — ensaio SQL com rollback integral"):
 assert any(x["name"]==n and x["status"]=="completed" and x["conclusion"]=="success" for x in r),n
 print("CI_APROVADO:",n)
PY
if command -v node >/dev/null; then node --experimental-global-webcrypto --test "$F/ifood-orders/live-parity.test.mjs" > edge-tests.log 2>&1; fi
FASE=CLONE
docker exec supabase-db pg_dump -U postgres -d postgres --schema-only --no-publications --no-subscriptions --lock-wait-timeout=5s -Fc > schema.dump
IMAGE=$(docker inspect -f '{{.Image}}' supabase-db)
PRELOAD=$(docker exec supabase-db psql -X -U postgres -d postgres -Atc 'SHOW shared_preload_libraries;')
docker run -d --name "$C" --network none --cpus=1 --memory=1g --user postgres -e PRELOAD="$PRELOAD" --entrypoint /bin/sh "$IMAGE" -c '
 set -eu
 D=$(mktemp -d /tmp/pitacco-db-XXXXXX)
 BIN=$(pg_config --bindir)
 "$BIN/initdb" -D "$D" -U postgres --auth=trust
 exec "$BIN/postgres" -D "$D" -c listen_addresses="" -c unix_socket_directories=/tmp -c shared_preload_libraries="$PRELOAD"
' >/dev/null
CREATED=1
test "$(docker inspect -f '{{.HostConfig.NetworkMode}}' "$C")" = none
for I in $(seq 1 60); do docker exec "$C" pg_isready -h /tmp -U postgres >/dev/null 2>&1 && break; sleep 1; done
db(){ docker exec -i "$C" psql -X -h /tmp -U postgres -d postgres -v ON_ERROR_STOP=1 "$@"; }
db < "$BASE/roles-v3.sql" >/dev/null
db <<'SQL'
DO $$ BEGIN IF NOT EXISTS(SELECT 1 FROM pg_roles WHERE rolname='pgbouncer') THEN CREATE ROLE pgbouncer NOLOGIN; END IF; END $$;
SQL
docker exec -i "$C" pg_restore -h /tmp -U postgres -d postgres --exit-on-error < schema.dump >restore.log 2>&1
db < "$BASE/catalogo.sql" >/dev/null
db -1 -f - < "$SQL" >policy.log 2>&1
grep IFOOD_AUTOMATIC_VERIFIED_ROLLOUT_AND_99FOOD_REQUESTS_READY policy.log
# Reuse the actual previously approved fixture, replacing manual rollout with
# assertions that current and future shops get the same automatic policy.
python3 - "$M/stage3c_live_ifood_fixture.sql" <<'PY'
from pathlib import Path
import sys
s=Path(sys.argv[1]).read_text()
for table in ("marketplace_intake_rollout_v2","marketplace_99food_scope_v2","marketplace_99food_runtime_v2"):
 old=f"ALTER TABLE pitacco_private.{table} DROP CONSTRAINT multilojas_stage2_hold;"
 assert s.count(old)==1
 s=s.replace(old,'')
old=" INSERT INTO pitacco_private.marketplace_intake_rollout_v2(store_id,provider) VALUES(a,'ifood');"
assert s.count(old)==1
s=s.replace(old," ASSERT (SELECT count(*)=2 FROM pitacco_private.marketplace_intake_rollout_v2 WHERE store_id=a AND NOT enabled);")
old=" UPDATE pitacco_private.marketplace_intake_rollout_v2 SET enabled=true WHERE store_id=a AND provider='ifood';"
assert s.count(old)==1
s=s.replace(old," ASSERT (SELECT enabled FROM pitacco_private.marketplace_intake_rollout_v2 WHERE store_id=a AND provider='ifood');\n ASSERT NOT (SELECT enabled FROM pitacco_private.marketplace_intake_rollout_v2 WHERE store_id=a AND provider='99food');")
Path("fixture-auto.sql").write_text(s)
PY
{ echo 'BEGIN;'; echo "SET LOCAL pitacco.multilojas_rehearsal='isolated';"; cat fixture-auto.sql; echo 'ROLLBACK;'; } | db >fixture.log 2>&1
grep THREE_IFOOD_AUTH_INTAKE_BRAND_SCENARIOS_OK fixture.log
# Verify all new accounts remain pending without verified authorization.
db <<'SQL'
BEGIN;
DO $$
DECLARE s uuid:=gen_random_uuid(); m uuid:=gen_random_uuid(); c uuid;
BEGIN
 INSERT INTO auth.users(id,email) VALUES(m,m::text||'@example.invalid');
 INSERT INTO public.stores(id,name) VALUES(s,'Synthetic future store');
 INSERT INTO public.store_members(store_id,user_id,role) VALUES(s,m,'gestor');
 ASSERT (SELECT count(*)=2 FROM pitacco_private.marketplace_intake_rollout_v2 WHERE store_id=s AND NOT enabled);
 PERFORM set_config('request.jwt.claim.sub',m::text,true);
 c:=public.pitacco_marketplace_99food_request_v2(s,'9000000000000090001');
 ASSERT EXISTS(SELECT 1 FROM pitacco_private.marketplace_connections_v2 WHERE id=c AND store_id=s AND state='pending');
 ASSERT NOT pitacco_private.marketplace_99food_admission_ready_v2(c,s);
 ASSERT pitacco_private.marketplace_99food_runtime_registry_v2()='[]'::jsonb;
END $$;
ROLLBACK;
SQL
echo POLITICA_ATUAL_FUTURA_E_TRES_CONTAS_IFOOD_APROVADA
# Smoke only OPTIONS (no credentials, no requests to a marketplace).
probe_edge(){
 local code
 # The root iFood order endpoint deliberately returns 405 for OPTIONS.
 # Test its real courier preflight and the shipping preflight separately.
 code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' -X OPTIONS -H 'Origin: https://entregador.pitacco.com.br' https://api.pitacco.com.br/functions/v1/ifood-orders/driver-action) || return 1
 echo "HTTP_IFOOD_DRIVER_ACTION=$code"
 test "$code" = 204 || return 1
 code=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' -X OPTIONS -H 'Origin: https://app.pitacco.com.br' https://api.pitacco.com.br/functions/v1/ifood-shipping) || return 1
 echo "HTTP_IFOOD_SHIPPING=$code"
 test "$code" = 204 || return 1
}
wait_edge(){
 for i in $(seq 1 60); do
  if [ "$(docker inspect -f '{{.State.Health.Status}}' "$E")" = healthy ]; then return 0; fi
  sleep 2
 done
 return 1
}
FASE=EDGE_SMOKE_PRECHECK
probe_edge
FASE=PRODUCAO_PRECHECK
docker exec -i supabase-db psql -X -U postgres -d postgres -v ON_ERROR_STOP=1 <<'SQL'
BEGIN READ ONLY;
DO $$ BEGIN
 IF EXISTS(SELECT 1 FROM public.deliveries WHERE source='ifood' AND status NOT IN ('entregue','cancelada'))
 THEN RAISE EXCEPTION 'AGUARDE_ENTREGAS_IFOOD_EM_ANDAMENTO'; END IF;
 IF (SELECT count(*) FROM pitacco_private.ifood_control)<>1 THEN RAISE EXCEPTION 'IFOOD_CONTROL_UNAVAILABLE'; END IF;
 IF EXISTS(SELECT 1 FROM pitacco_private.ifood_events WHERE done_at IS NULL AND attempts<10 AND lease IS NOT NULL AND run_at>now())
 THEN RAISE EXCEPTION 'AGUARDE_PROCESSAMENTO_IFOOD'; END IF;
END $$;
ROLLBACK;
SQL
check_live
FASE=EDGE_PUBLICACAO
cp -a "$EDGE/ifood-orders/handler.mjs" handler.before
cp -a handler.before "$EDGE/ifood-orders/.handler.multishop.$$"
cat "$F/ifood-orders/handler.mjs" > "$EDGE/ifood-orders/.handler.multishop.$$"
test "$(git hash-object "$EDGE/ifood-orders/.handler.multishop.$$")" = 327ca699f0c02b80a1111979a524eb8d40db11bf
EDGE_CHANGED=1
mv -T "$EDGE/ifood-orders/.handler.multishop.$$" "$EDGE/ifood-orders/handler.mjs"
docker restart "$E" >/dev/null
wait_edge
probe_edge
echo EDGE_IFOOD_PUBLICADA_SEM_SUBSTITUIR_OUTRAS_FUNCOES
FASE=SQL_PUBLICACAO
# Enable requests, not self-authorization; existing owner approval remains mandatory.
{ cat "$SQL"; echo "UPDATE pitacco_private.ifood_control SET merchant_linking=true WHERE singleton;"; } |
 docker exec -i supabase-db psql -X -U postgres -d postgres -1 -v ON_ERROR_STOP=1 -f - >production.log 2>&1
SQL_COMMIT=1
grep IFOOD_AUTOMATIC_VERIFIED_ROLLOUT_AND_99FOOD_REQUESTS_READY production.log
FASE=CONFERENCIA
docker exec -i supabase-db psql -X -U postgres -d postgres -v ON_ERROR_STOP=1 <<'SQL'
BEGIN READ ONLY;
SELECT provider,enabled,count(*) FROM pitacco_private.marketplace_intake_rollout_v2 GROUP BY 1,2 ORDER BY 1,2;
SELECT provider,state,count(*) FROM pitacco_private.marketplace_connections_v2 GROUP BY 1,2 ORDER BY 1,2;
SELECT merchant_linking FROM pitacco_private.ifood_control;
SELECT jsonb_array_length(pitacco_private.marketplace_99food_runtime_registry_v2()) AS novas_99food_ativas;
ROLLBACK;
SQL
systemctl is-active pitacco-99food-production-receiver.service pitacco-99food-production-courier.service pitacco-99food-multishop-ingress.service
echo IFOOD_APROVACAO_E_HABILITACAO_AUTOMATICA_INSTALADAS
echo 99FOOD_CADASTRO_PENDENTE_AUTORIZACAO_REAL_E_ATIVACAO
echo PENDENTE_HOMOLOGACAO_PEDIDOS_REAIS_E_PUBLICACAO_CLIENTES
FASE=CONCLUIDO
