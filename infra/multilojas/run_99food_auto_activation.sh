#!/usr/bin/env bash
# Install guarded automatic activation, without inventing real credentials or
# switching the main 99Food account to the scoped runtime.
set -Eeuo pipefail
umask 077
test "$(id -u)" = 0
BASE=/root/pitacco-multilojas-qbF6C8
REPO=juniorclerio37-creator/pitacco
REV=d87c218623c031442939834d657a81e76aa4d8ca
SRC=$(cd "$(dirname "$0")" && pwd)
TARGET=/opt/pitacco-99food-production/multishop
DIR=$(mktemp -d "$BASE/99food-auto-XXXXXX")
C="pitacco-99food-auto-$BASHPID"
CREATED=0
COMMITTED=0
FASE=PRECHECK
UNIT=pitacco-99food-multishop-auto-activation
cleanup(){
 rc=$?
 trap - EXIT
 if [ "$rc" != 0 ]; then
  for f in "$DIR"/{restore,policy,fixture,production}.log; do
   if [ -f "$f" ]; then grep -E 'ERROR:|CONTEXT:' "$f" | tail -n 8 || true; fi
  done
 fi
 if [ "$CREATED" = 1 ]; then docker rm -f "$C" >/dev/null 2>&1 || true; fi
 echo "FASE=$FASE"
 echo "SQL_COMMIT=$COMMITTED"
 echo "LOGS_PRIVADOS=$DIR"
 echo "RESULTADO=$rc"
 exit "$rc"
}
trap cleanup EXIT
cd "$DIR"
test "$(cat "$TARGET/.source-revision")" = "$REV"
test "$(git hash-object "$SRC/stage5_99food_auto_activation.sql")" = c9bcee1955e71be92370987b6fecf6b4bde01dfb
test "$(git hash-object "$SRC/multishop_auto_activation.py")" = 916341a1d54023bad9cca4c9bf2eb43c5b5b355f
test "$(git hash-object "$SRC/test_multishop_auto_activation.py")" = b408b3daf67d0dfcda8266f3d25a07fc57a752fc
for unit in pitacco-99food-production-receiver.service pitacco-99food-production-courier.service pitacco-99food-multishop-ingress.service pitacco-99food-multishop-scheduler.timer pitacco-99food-multishop-manifest-sync.timer; do systemctl is-active --quiet "$unit"; done
test -S /run/pitacco-99food-multishop/ingress.sock
git init -q source-git
git -C source-git -c credential.helper= -c 'credential.helper=!gh auth git-credential' fetch --quiet --depth=1 "https://github.com/$REPO.git" "$REV"
test "$(git -C source-git rev-parse FETCH_HEAD)" = "$REV"
mkdir -m700 source
git -C source-git archive "$REV" infra/multilojas | tar -x -C source
M="$DIR/source/infra/multilojas"
test "$(git hash-object "$M/stage3d_credential_stage.py")" = 0fe0eefda322f08299fb5ecda69f97c65491f6ca
test "$(git hash-object "$M/stage3e_account_coordinator.py")" = 6e95d48feef1f1674cb9e82685c08ab5e36da044
test "$(git hash-object "$M/stage3b_live_admission_fixture.sql")" = 748cebe7e044af4ce72a99df600eb1e3652aabc9
mkdir test-host
cp "$TARGET"/*.py test-host/
cp "$M/stage3d_credential_stage.py" "$M/stage3e_account_coordinator.py" test-host/
cp "$SRC/multishop_auto_activation.py" "$SRC/test_multishop_auto_activation.py" test-host/
(cd test-host && python3 -B -m unittest -q test_multishop_auto_activation test_multishop_runtime test_multishop_ingress test_multishop_manifest_sync test_scoped_operational_admission test_intake_worker) > host-tests.log 2>&1
tail -n 4 host-tests.log
echo AUTO_ATIVACAO_HOST_TESTADA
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
db -1 -f - < "$SRC/stage5_99food_auto_activation.sql" >policy.log 2>&1
grep 99FOOD_AUTO_ACTIVATION_GUARDED_READY policy.log
python3 - "$M/stage3b_live_admission_fixture.sql" <<'PY'
from pathlib import Path
import sys
s=Path(sys.argv[1]).read_text()
for table in ("marketplace_intake_rollout_v2","marketplace_99food_scope_v2","marketplace_99food_runtime_v2"):
 old=f"ALTER TABLE pitacco_private.{table} DROP CONSTRAINT multilojas_stage2_hold;"
 assert s.count(old)==1
 s=s.replace(old,"")
old=" insert into pitacco_private.marketplace_intake_rollout_v2(store_id,provider,enabled) values(a,'99food',true);"
assert s.count(old)==1
s=s.replace(old," assert not (select enabled from pitacco_private.marketplace_intake_rollout_v2 where store_id=a and provider='99food');")
old="""  perform pitacco_private.marketplace_99food_stage_verified_v2(a,c,'9000000000000000800','operational-fixture-'||i,(9000000000000000800+i)::text,'Brand '||i);
  update pitacco_private.marketplace_99food_scope_v2 set enabled=true where connection_id=c;
  insert into pitacco_private.marketplace_99food_runtime_v2(connection_id,admission_enabled,native_enabled,partner_enabled,cutover_at)
  values(c,true,true,true,now()-interval '1 minute');"""
new="""  perform pitacco_private.marketplace_99food_prepare_held_v2(a,c,'9000000000000000800','operational-fixture-'||i,(9000000000000000800+i)::text,'Brand '||i);
  -- The synthetic fixture fixes its event timestamp before enrollment.
  update pitacco_private.marketplace_99food_runtime_v2 set cutover_at=now()-interval '1 minute' where connection_id=c;
  begin
   update pitacco_private.marketplace_99food_scope_v2 set enabled=true where connection_id=c;
   raise exception 'unverified scope enabled';
  exception when raise_exception then if sqlerrm<>'99FOOD_VERIFIED_ACTIVATION_REQUIRED' then raise; end if; end;
  begin
   update pitacco_private.marketplace_99food_runtime_v2 set admission_enabled=true where connection_id=c;
   raise exception 'unverified runtime enabled';
  exception when raise_exception then if sqlerrm<>'99FOOD_VERIFIED_ACTIVATION_REQUIRED' then raise; end if; end;
  assert not pitacco_private.marketplace_99food_admission_ready_v2(c,a);
  begin
   perform pitacco_private.marketplace_99food_activate_verified_v2(c,a,'9000000000000000800','wrong-shop',(9000000000000000800+i)::text,floor(extract(epoch from clock_timestamp()))::bigint);
   raise exception 'wrong binding activated';
  exception when raise_exception then if sqlerrm<>'99FOOD_ACTIVATION_SCOPE' then raise; end if; end;
  result:=pitacco_private.marketplace_99food_activate_verified_v2(c,a,'9000000000000000800','operational-fixture-'||i,(9000000000000000800+i)::text,floor(extract(epoch from clock_timestamp()))::bigint);
  assert result->>'status'='activated';
  assert (select actions_enabled and print_enabled and delivery_enabled and own_logistics_enabled and operational_admission_enabled from pitacco_private.marketplace_99food_runtime_v2 where connection_id=c);"""
assert s.count(old)==1
s=s.replace(old,new)
old="  raise notice 'CONTA_%_ADMISSAO_NORMAL_OPERACIONAL_RECUPERADA_OK',i;"
assert s.count(old)==1
s=s.replace(old,"""  update pitacco_private.marketplace_99food_scope_v2 set enabled=false where connection_id=c;
  result:=pitacco_private.marketplace_99food_activate_verified_v2(c,a,'9000000000000000800','operational-fixture-'||i,(9000000000000000800+i)::text,floor(extract(epoch from clock_timestamp()))::bigint);
  assert result->>'status'='already_verified';
  assert not pitacco_private.marketplace_99food_admission_ready_v2(c,a);
  assert not exists(select 1 from jsonb_array_elements(pitacco_private.marketplace_99food_activation_candidates_v2()) t where t->>'connection_id'=c::text);
"""+old)
Path("fixture-auto.sql").write_text(s)
PY
{ echo 'BEGIN;'; echo "SET LOCAL pitacco.multilojas_rehearsal='isolated';"; cat fixture-auto.sql; echo 'ROLLBACK;'; } | db >fixture.log 2>&1
grep NINE_SYNTHETIC_ADMISSIONS_OK fixture.log
db <<'SQL'
DO $$ BEGIN
 ASSERT pitacco_private.marketplace_99food_runtime_registry_v2()='[]'::jsonb;
 ASSERT NOT EXISTS(SELECT 1 FROM pitacco_private.marketplace_99food_verified_activation_v2);
 ASSERT NOT EXISTS(SELECT 1 FROM public.orders);
END $$;
SQL
echo TRES_CONTAS_NOVE_ADMISSOES_E_GUARDAS_OK
FASE=HOST_INSTALL
put(){ local src="$1" dst="$2"; if [ -e "$dst" ] || [ -L "$dst" ]; then test ! -L "$dst"; cmp -s "$src" "$dst"; else install -o root -g root -m0600 "$src" "$dst"; fi; }
put "$M/stage3d_credential_stage.py" "$TARGET/stage3d_credential_stage.py"
put "$M/stage3e_account_coordinator.py" "$TARGET/stage3e_account_coordinator.py"
put "$SRC/multishop_auto_activation.py" "$TARGET/multishop_auto_activation.py"
put "$SRC/test_multishop_auto_activation.py" "$TARGET/test_multishop_auto_activation.py"
cat > "$UNIT.service" <<'EOF'
[Unit]
Description=Pitacco 99Food verified account automatic activation
After=docker.service pitacco-99food-multishop-ingress.service
[Service]
Type=oneshot
User=root
WorkingDirectory=/opt/pitacco-99food-production/multishop
Environment=PYTHONDONTWRITEBYTECODE=1
Environment=PITACCO_99FOOD_MULTISHOP_AUTO_ACTIVATION_ENABLED=true
ExecStart=/usr/bin/python3 -B /opt/pitacco-99food-production/multishop/multishop_auto_activation.py once
UMask=0077
NoNewPrivileges=yes
PrivateTmp=yes
TimeoutStartSec=300
EOF
cat > "$UNIT.timer" <<'EOF'
[Unit]
Description=Activate only freshly verified 99Food marketplace accounts
[Timer]
OnActiveSec=5s
OnUnitInactiveSec=60s
AccuracySec=1s
[Install]
WantedBy=timers.target
EOF
for f in "$UNIT.service" "$UNIT.timer"; do
 if [ -e "/etc/systemd/system/$f" ]; then cmp -s "$f" "/etc/systemd/system/$f"; else install -o root -g root -m0644 "$f" "/etc/systemd/system/$f"; fi
done
systemctl daemon-reload
FASE=SQL_PUBLICACAO
docker exec -i supabase-db psql -X -U postgres -d postgres -1 -v ON_ERROR_STOP=1 -f - < "$SRC/stage5_99food_auto_activation.sql" >production.log 2>&1
COMMITTED=1
grep 99FOOD_AUTO_ACTIVATION_GUARDED_READY production.log
FASE=TIMER
systemctl start "$UNIT.service"
journalctl -u "$UNIT.service" -n 8 --no-pager -o cat | grep -E '99FOOD_AUTO_ACTIVATION .*"status": "checked"'
systemctl enable --now "$UNIT.timer"
systemctl is-active "$UNIT.timer" pitacco-99food-production-receiver.service pitacco-99food-production-courier.service pitacco-99food-multishop-ingress.service
FASE=CONFERENCIA
docker exec -i supabase-db psql -X -U postgres -d postgres -v ON_ERROR_STOP=1 <<'SQL'
BEGIN READ ONLY;
SELECT provider,enabled,count(*) FROM pitacco_private.marketplace_intake_rollout_v2 GROUP BY 1,2 ORDER BY 1,2;
SELECT jsonb_array_length(pitacco_private.marketplace_99food_activation_candidates_v2()) AS candidatas_99food,
 jsonb_array_length(pitacco_private.marketplace_99food_runtime_registry_v2()) AS novas_99food_ativas;
SELECT count(*) AS ativacoes_verificadas FROM pitacco_private.marketplace_99food_verified_activation_v2;
ROLLBACK;
SQL
echo AUTOMACAO_99FOOD_INSTALADA_SEM_MIGRAR_CONTA_PRINCIPAL
echo PENDENTE_AUTORIZACOES_REAIS_HOMOLOGACAO_E_CLIENTES
FASE=CONCLUIDO
