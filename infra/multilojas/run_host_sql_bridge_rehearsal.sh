#!/usr/bin/env bash
# Unified bridge rehearsal. No installation, no active service restart,
# no actual provider request. Any mismatch stops the corresponding test.
set -Eeuo pipefail
umask 077
BASE=/root/pitacco-multilojas-qbF6C8
REPO=juniorclerio37-creator/pitacco
REV=f60f53d94674f9bf26178e43a9be11225ebd074b
HOST=/opt/pitacco-99food-production/v4
test -s "$BASE/roles-v3.sql"
test -s "$BASE/catalogo.sql"
DIR=$(mktemp -d "$BASE/bridge-XXXXXX")
cd "$DIR"
C="pitacco-multilojas-bridge-${BASHPID}"
[[ "$C" =~ ^pitacco-multilojas-bridge-[0-9]+$ ]] || { echo "NOME_CLONE_INVALIDO"; exit 1; }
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
fetch stage3c_host_intake_rehearsal.py 449e8d99578ea64bbe654883f2270317e25b853d
fetch scoped_database_transport_v2.py 2ce01e5ba5818bd438957e281d8fb880f1a89223
fetch stage3c_host_sql_bridge_test.py aa7cfcd3be98d1b5de22a57dd610b2d46784f4c1
echo "PACOTES_INTEGRACAO_VERIFICADOS"
FASE=CLONE
# Fresh schema-only export: fail rather than using an outdated live baseline.
docker exec supabase-db pg_dump -U postgres -d postgres --schema-only --no-publications --no-subscriptions --lock-wait-timeout=5s -Fc > schema.dump
test -s schema.dump
IMAGE=$(docker inspect -f '{{.Image}}' supabase-db)
PRELOAD=$(docker exec supabase-db psql -X -U postgres -d postgres -Atc "SHOW shared_preload_libraries;")
docker run -d --name "$C" --label pitacco.rehearsal=stage3c-bridge --network none --cpus=1 --memory=1g --user postgres -e PRELOAD="$PRELOAD" --entrypoint /bin/sh "$IMAGE" -c '
 set -eu
 D=$(mktemp -d /tmp/pitacco-db-XXXXXX)
 BIN=$(pg_config --bindir)
 "$BIN/initdb" -D "$D" -U ml_clone_admin --auth=trust
 exec "$BIN/postgres" -D "$D" -c listen_addresses="" -c unix_socket_directories=/tmp -c shared_preload_libraries="$PRELOAD"
' >/dev/null
CREATED=1
test "$(docker inspect -f '{{.HostConfig.NetworkMode}}' "$C")" = none
for I in $(seq 1 60); do
 docker exec "$C" pg_isready -h /tmp -U ml_clone_admin -d postgres >/dev/null 2>&1 && break
 sleep 1
done
# PostgreSQL never permits demoting the bootstrap role. Bootstrap a dedicated
# administrator and create postgres as an ordinary, temporarily privileged role.
# All commands in this block target only the disposable networkless clone.
docker exec -i "$C" psql -X -h /tmp -U ml_clone_admin -d postgres -v ON_ERROR_STOP=1 <<'SQL'
CREATE ROLE postgres LOGIN SUPERUSER;
ALTER DATABASE postgres OWNER TO postgres;
SQL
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
FASE=HOST_SQL_REAL
# Only the disposable database: synthetic accounts and exact live privacy
# contract. The clone label and disabled network are independently checked.
db <<'SQL'
ALTER TABLE pitacco_private.marketplace_intake_rollout_v2 DROP CONSTRAINT multilojas_stage2_hold;
ALTER TABLE pitacco_private.marketplace_99food_scope_v2 DROP CONSTRAINT multilojas_stage2_hold;
ALTER TABLE pitacco_private.marketplace_99food_runtime_v2 DROP CONSTRAINT multilojas_stage2_hold;
DO $seed$
DECLARE
 a uuid:='d4090000-0000-4000-8000-000000000001';
 manager uuid:=gen_random_uuid(); c uuid; i integer;
BEGIN
 INSERT INTO auth.users(id,email) VALUES(manager,manager::text||'@example.invalid');
 INSERT INTO public.stores(id,name,delivery_mode,dispatch_mode,latitude,longitude)
 VALUES(a,'Synthetic host SQL bridge','propria','manual',-22.75,-43.43);
 INSERT INTO public.store_members(store_id,user_id,role) VALUES(a,manager,'gestor');
 INSERT INTO pitacco_private.commercial_contracts(store_id,revision,plan_code,effective_from,terms,assigned_by)
 SELECT a,v.revision,'free',(now() at time zone 'America/Sao_Paulo')::date-7,x,manager
 FROM pitacco_private.plan_catalog_versions v CROSS JOIN LATERAL jsonb_array_elements(v.plans) x
 WHERE v.revision=(select revision from public.pitacco_plan_catalog_signal where singleton) AND x->>'code'='free';
 UPDATE public.acceptance_settings SET enabled=true,mode='automatic' WHERE store_id=a AND source='99food';
 IF NOT FOUND THEN INSERT INTO public.acceptance_settings(store_id,source,enabled,mode) VALUES(a,'99food',true,'automatic'); END IF;
 INSERT INTO pitacco_private.marketplace_intake_rollout_v2(store_id,provider,enabled) VALUES(a,'99food',true);
 FOR i IN 1..3 LOOP
  INSERT INTO pitacco_private.marketplace_connections_v2(store_id,provider,environment,external_shop_id,slot)
  VALUES(a,'99food','production',(9000000000000050000+i)::text,i) RETURNING id INTO c;
  PERFORM pitacco_private.marketplace_99food_stage_verified_v2(a,c,(9000000000000040000+i)::text,'synthetic-shop-'||i,(9000000000000050000+i)::text,'Synthetic brand '||i);
  UPDATE pitacco_private.marketplace_99food_scope_v2 SET enabled=true WHERE connection_id=c;
  INSERT INTO pitacco_private.marketplace_99food_runtime_v2(connection_id,admission_enabled,native_enabled,partner_enabled,actions_enabled,cutover_at)
  VALUES(c,true,true,true,true,now()-interval '1 minute');
 END LOOP;
END $seed$;
SQL
# In live v4 postgres is intentionally not a superuser. Reproduce the
# privilege drop, rather than weakening ADMISSION_LOG_SAFE for the test.
docker exec -i "$C" psql -X -h /tmp -U ml_clone_admin -d postgres -v ON_ERROR_STOP=1 <<'SQL'
ALTER ROLE postgres NOSUPERUSER;
DO $verify$
BEGIN
 IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='ml_clone_admin' AND rolsuper)
 OR NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='postgres' AND NOT rolsuper AND rolcanlogin)
 THEN RAISE EXCEPTION 'CLONE_ROLE_ISOLATION_FAILED'; END IF;
END $verify$;
SQL
echo "PRIVILEGIOS_CLONE_SEPARADOS_OK"
if ! python3 -B stage3c_host_sql_bridge_test.py "$HOST" "$C" > bridge.log 2>&1; then
 tail -n 25 bridge.log
 exit 1
fi
cat bridge.log
echo "TRANSPORTE_HOST_SQL_CLONE_APROVADO"
FASE=REVOGACAO
docker exec -i "$C" psql -X -h /tmp -U ml_clone_admin -d postgres -v ON_ERROR_STOP=1 <<'SQL'
SET plpgsql.check_asserts=on;
DO $revoke$
DECLARE c uuid; s uuid;
BEGIN
 SELECT id,store_id INTO STRICT c,s FROM pitacco_private.marketplace_connections_v2 WHERE slot=2 AND provider='99food';
 UPDATE pitacco_private.marketplace_99food_scope_v2 SET enabled=false WHERE connection_id=c;
 ASSERT NOT pitacco_private.marketplace_99food_admission_ready_v2(c,s);
 ASSERT jsonb_array_length(pitacco_private.marketplace_99food_runtime_registry_v2())=2;
 ASSERT (SELECT count(*) FROM public.orders)=6;
 ASSERT (SELECT count(*) FROM pitacco_private.marketplace_order_identity_v2)=6;
END $revoke$;
SQL
echo "REVOGACAO_ISOLADA_SEM_PERDA_DE_PEDIDOS_OK"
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
echo "=== INVENTARIO_IFOOD_EDGE_CRON ==="
docker exec -i supabase-db psql -X -U postgres -d postgres -v ON_ERROR_STOP=1 <<'SQL'
BEGIN READ ONLY;
SELECT jobname,schedule,active FROM cron.job WHERE lower(jobname) LIKE '%ifood%' ORDER BY jobname;
SELECT n.nspname,p.proname,pg_get_function_identity_arguments(p.oid) AS args,md5(pg_get_functiondef(p.oid)) AS fingerprint
FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
WHERE p.prokind='f' AND n.nspname IN ('public','pitacco_private') AND p.proname ILIKE '%ifood%'
ORDER BY n.nspname,p.proname,p.oid;
COMMIT;
SQL
EDGE=/opt/pitacco-supabase/volumes/functions
if [ -d "$EDGE" ]; then
 find "$EDGE" -type f -path '*ifood*' \( -name '*.ts' -o -name '*.js' \) -exec sha256sum {} + | sort
fi
echo "PENDENTE: CREDENCIAIS_REAIS_ROTEAMENTO_IFOOD_IMPRESSAO_TRANSPORTE_DEMAIS_WORKERS_DEPLOY_HOMOLOGACAO"
FASE=CONCLUIDO
echo "ENSAIO_UNIFICADO_TRANSPORTE_REAL_OK"
echo "PRODUCAO_PRESERVADA"
