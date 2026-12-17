#!/usr/bin/env bash
# Unified parity delta + pre-publication package. Never changes production,
# enables services, publishes artifacts, calls real providers or removes holds.
set -Eeuo pipefail
umask 077
BASE=/root/pitacco-multilojas-qbF6C8
REPO=juniorclerio37-creator/pitacco
REV=4e8087b81dd8d1d0c64018f0469f13aa26944163
DIR=$(mktemp -d "$BASE/release-paridade-XXXXXX")
cd "$DIR"
C="pitacco-multilojas-release-$BASHPID"
CREATED=0
FASE=PREPARACAO
cleanup(){
 RC=$?
 if [ "$RC" -ne 0 ]; then
  for f in restore.log overlay.log; do
   if [ -f "$f" ]; then grep -E 'ERROR:|CONTEXT:|DETAIL:' "$f" | tail -n 12 || true; fi
  done
 fi
 if [ "$CREATED" = 1 ]; then docker rm -f "$C" >/dev/null 2>&1 || true; fi
 echo "FASE_FINAL=$FASE"
 echo "PACOTE_PRIVADO=$DIR"
 echo "NENHUMA_ATIVACAO_PUBLICACAO_OU_ALTERACAO_PRODUCAO"
 echo "RESULTADO: $RC"
}
trap cleanup EXIT
test -s "$BASE/roles-v3.sql"
test -s "$BASE/catalogo.sql"
# Full release tree, verified by Git object ID, no global credential change.
git init -q source-git
git -C source-git -c credential.helper= -c 'credential.helper=!gh auth git-credential' fetch --quiet --depth=1 "https://github.com/$REPO.git" "$REV"
test "$(git -C source-git rev-parse FETCH_HEAD)" = "$REV"
mkdir -m 700 source
git -C source-git archive "$REV" | tar -x -C source
echo "REVISAO_COMPLETA_FIXADA=$REV"
M="$DIR/source/infra/multilojas"
W="$DIR/source/infra/99food-production"
FASE=RECEPTOR_WORKERS
# Only synthetic tests. The local gate test exercises peer UID with a real
# Unix socket; its query and provider evidence are test fixtures.
(cd "$W" && python3 -B -m unittest -v test_multishop_registry_gate test_multishop_host_routes test_multishop_action_database test_multishop_operations_database test_multishop_runtime test_scoped_external_completion) > host-tests.log 2>&1 || { tail -n 45 host-tests.log; exit 1; }
tail -n 10 host-tests.log
echo "RECEPTOR_GATE_ADAPTADORES_RUNTIME_TESTADOS"
FASE=BANCO_INTEGRADO
docker exec supabase-db pg_dump -U postgres -d postgres --schema-only --no-publications --no-subscriptions --lock-wait-timeout=5s -Fc > schema.dump
test -s schema.dump
IMAGE=$(docker inspect -f '{{.Image}}' supabase-db)
PRELOAD=$(docker exec supabase-db psql -X -U postgres -d postgres -Atc "SHOW shared_preload_libraries;")
docker run -d --name "$C" --label pitacco.rehearsal=stage3f-release --network none --cpus=1 --memory=1g --user postgres -e PRELOAD="$PRELOAD" --entrypoint /bin/sh "$IMAGE" -c '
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
 IF NOT EXISTS(SELECT 1 FROM pg_roles WHERE rolname='pgbouncer') THEN CREATE ROLE pgbouncer NOLOGIN; END IF;
END $$;
SQL
docker exec -i "$C" pg_restore -h /tmp -U postgres -d postgres --exit-on-error < schema.dump > restore.log 2>&1
db < "$BASE/catalogo.sql" >/dev/null
echo "CLONE_ATUAL_ISOLADO_OK"
# Assemble verified overlays, not the obsolete schema_candidate migration.
# These are still clone-only routines, not an approved live migration.
{
 echo "SET LOCAL pitacco.multilojas_rehearsal='isolated';"
 cat "$M/stage3b_live_scope_rehearsal.sql" "$M/stage3b_live_admission_rehearsal.sql" "$M/stage3b_live_finance_rehearsal.sql" "$M/stage3b_live_cancel_auto_rehearsal.sql" "$M/stage3c_live_ifood_print_rehearsal.sql"
 sed '/^DO \$fixture\$/,$d' "$M/stage3d_held_enrollment_rehearsal.sql"
} > overlay-clone-only.sql
db -1 -f - < overlay-clone-only.sql > overlay.log 2>&1
grep -E 'MULTILOJAS_3B|IFOOD_LIVE_SCOPE|LIVE_IFOOD_BODY_PRESERVED' overlay.log
db <<'SQL'
SET plpgsql.check_asserts=on;
DO $$
BEGIN
 ASSERT NOT EXISTS(SELECT 1 FROM public.orders);
 ASSERT NOT EXISTS(SELECT 1 FROM pitacco_private.marketplace_connections_v2);
 ASSERT (SELECT count(*) FROM pg_constraint WHERE conname='multilojas_stage2_hold' AND convalidated)=3;
 ASSERT pitacco_private.marketplace_99food_runtime_registry_v2()='[]'::jsonb;
 ASSERT NOT has_function_privilege('authenticated','pitacco_private.marketplace_99food_prepare_held_v2(uuid,uuid,text,text,text,text)','EXECUTE');
END $$;
SQL
echo "OVERLAYS_99FOOD_IFOOD_IMPRESSAO_CADASTRO_COEXISTEM_COM_HOLDS"
FASE=CONCLUSAO_OFICIAL_HOST_SQL
python3 -B "$M/stage3f_external_completion_bridge.py" "$C" "$W" "$M/stage3b_live_own_payment_fixture.sql" > bridge.log 2>&1 || { tail -n 20 bridge.log; exit 1; }
cat bridge.log
# Synthetic accounts remain exclusively in the discarded clone.
FASE=COMPATIBILIDADE_HOST
# Exact currently installed v4 code is not presumed identical to repo code.
# Report filenames/hashes only; never export secrets or source contents.
python3 -B - "$M" "$W" <<'PY'
import sys,pathlib,hashlib,json
sys.path.insert(0,sys.argv[1])
import stage3c_host_intake_rehearsal as intake
import stage3c_host_operations_rehearsal as ops
host=pathlib.Path("/opt/pitacco-99food-production/v4")
candidate=pathlib.Path(sys.argv[2])
hashes=intake.HASHES|ops.EXTRA
mismatch=[];different=[];missing=[]
for name,expected in sorted(hashes.items()):
 p=host/name;q=candidate/name
 if not p.is_file() or hashlib.sha256(p.read_bytes()).hexdigest()!=expected:mismatch.append(name)
 if not q.is_file():missing.append(name)
 elif p.is_file() and hashlib.sha256(p.read_bytes()).digest()!=hashlib.sha256(q.read_bytes()).digest():different.append(name)
print(json.dumps(dict(baseline_verificada=len(hashes)-len(mismatch),baseline_alterada=mismatch,modulos_candidatos_diferentes=different,modulos_ausentes=missing),ensure_ascii=False))
print("PARIDADE_HOST_FINAL_PENDENTE" if mismatch or different or missing else "HASHES_HOST_CANDIDATO_COINCIDENTES")
PY
FASE=EDGE_WINDOWS_CI
# Gather live Edge fingerprints and repository counterpart availability,
# without reading environment, tokens, cron commands or customer records.
python3 -B - "$DIR/source" <<'PY'
import sys,pathlib,hashlib,json,re
root=pathlib.Path(sys.argv[1]);live=pathlib.Path("/opt/pitacco-supabase/volumes/functions");candidate=root/"supabase/functions"
rows=[]
for p in sorted(live.glob("*")):
 if p.is_dir() and ("ifood" in p.name.lower() or "marketplace" in p.name.lower()):
  a=p/"index.ts";b=candidate/p.name/"index.ts"
  if a.is_file():
   # Print only RPC names, never source, environment values or credentials.
   def rpcs(path):
    if not path.is_file():return []
    return sorted(set(re.findall(r"\.rpc\s*\(\s*['\"]([a-zA-Z_][a-zA-Z0-9_]{0,100})['\"]",path.read_text())))
   rows.append(dict(funcao=p.name,sha256=hashlib.sha256(a.read_bytes()).hexdigest(),candidato=b.is_file(),igual=b.is_file() and hashlib.sha256(b.read_bytes()).digest()==hashlib.sha256(a.read_bytes()).digest(),rpc_live=rpcs(a),rpc_candidato=rpcs(b)))
print(json.dumps(rows,ensure_ascii=False))
print("EDGE_IFOOD_PUBLICACAO_REAL_PENDENTE")
PY
# CI status belongs only to the staged source revision, never an older build.
if gh api "repos/$REPO/actions/runs?head_sha=$REV&event=pull_request&per_page=100" > ci.json; then
 python3 -B - <<'PY'
import json
data=json.load(open("ci.json"))["workflow_runs"]
wanted=("99Food production verification","Pitacco Windows","Validar site e cardápio","Pitacco Entregador — testes","Pitacco — ensaio SQL com rollback integral","Pitacco Control Center — validar e publicar")
runs={}
for r in sorted(data,key=lambda x:x["id"]):runs[r["name"]]=r
for name in wanted:
 r=runs.get(name,{})
 print("CI",name,r.get("status","ausente"),r.get("conclusion") or "-",r.get("id","-"))
print("CI_SEIS_WORKFLOWS_APROVADOS" if all(runs.get(n,{}).get("conclusion")=="success" for n in wanted) else "CI_SEIS_WORKFLOWS_PENDENTES_OU_FALHOS")
PY
else
 echo "CI_NAO_VERIFICADO"
fi
FASE=ARTEFATOS
# Stage source and service definitions only; never install systemd units or
# send a Windows build to production. Candidate source remains private.
mkdir -m 700 pacote
cp -a "$W" pacote/99food-production
cp -a "$M/systemd" pacote/systemd
cp overlay-clone-only.sql pacote/
cp "$M/stage3d_credential_stage.py" "$M/stage3e_account_coordinator.py" "$M/scoped_database_transport_v2.py" pacote/99food-production/
printf '%s\n' "$REV" > pacote/REVISION
printf '%s\n' 'NOT_APPROVED_FOR_PRODUCTION' 'HOLDS_MUST_REMAIN' 'PROVIDER_REAL_AUTHORIZATION_PENDING' 'HOST_WORKER_PARITY_PENDING' 'EDGE_AND_WINDOWS_REAL_HOMOLOGATION_PENDING' > pacote/STATUS
(cd pacote && find . -type f ! -name SHA256SUMS -print0 | sort -z | xargs -0 sha256sum > SHA256SUMS && sha256sum -c SHA256SUMS >/dev/null)
echo "ARTEFATOS_CANDIDATOS_SEPARADOS_COM_HASHES"
FASE=CHECK_PRODUCAO
docker exec -i supabase-db psql -X -U postgres -d postgres -v ON_ERROR_STOP=1 <<'SQL'
BEGIN READ ONLY;
SELECT count(*) AS holds_validados FROM pg_constraint WHERE conname='multilojas_stage2_hold' AND convalidated;
SELECT count(*) AS novas_conexoes FROM pitacco_private.marketplace_connections_v2;
DO $$
BEGIN
 IF (SELECT count(*) FROM pg_constraint WHERE conname='multilojas_stage2_hold' AND convalidated)<>3
 OR EXISTS(SELECT 1 FROM pitacco_private.marketplace_connections_v2)
 THEN RAISE EXCEPTION 'PRODUCTION_STATE_CHANGED_REVIEW_REQUIRED'; END IF;
END $$;
COMMIT;
SQL
FASE=CONCLUIDO
echo "PARIDADE_CONCLUSAO_OFICIAL_ENSAIADA_E_PACOTE_UNIFICADO_PREPARADO"
echo "NAO_LIBERADO_PARA_ATIVACAO"
