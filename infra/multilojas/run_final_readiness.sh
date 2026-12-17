#!/usr/bin/env bash
# Unified final readiness check: synthetic socket tests + read-only live inventory.
# Never installs a service, writes production SQL, submits an order or reads secrets.
set -Eeuo pipefail
umask 077
REPO=juniorclerio37-creator/pitacco
REV=${1:?exact commit required}
[[ "$REV" =~ ^[0-9a-f]{40}$ ]]
BASE=/root/pitacco-multilojas-qbF6C8
DIR=$(mktemp -d "$BASE/final-readiness-XXXXXX")
trap 'rc=$?; echo "LOGS_PRIVADOS=$DIR"; echo "PRODUCAO_PRESERVADA"; echo "RESULTADO=$rc"' EXIT
cd "$DIR"
git init -q source-git
git -C source-git -c credential.helper= -c 'credential.helper=!gh auth git-credential' fetch --quiet --depth=1 "https://github.com/$REPO.git" "$REV"
test "$(git -C source-git rev-parse FETCH_HEAD)" = "$REV"
mkdir -m700 source
git -C source-git archive "$REV" | tar -x -C source
W="$DIR/source/infra/99food-production"
echo "REVISAO=$REV"
echo "=== RECEPCAO DINAMICA E WORKERS ==="
(cd "$W" && PITACCO_REQUIRE_INGRESS_SOCKET_TESTS=true python3 -B -m unittest -v test_multishop_ingress test_multishop_manifest_sync test_multishop_runtime test_multishop_host_routes test_multishop_registry_gate test_multishop_admission test_multishop_ambiguous_admission test_scoped_operational_admission test_scoped_external_completion) > tests.log 2>&1 || { tail -n 45 tests.log; exit 1; }
tail -n 8 tests.log
echo "RECEPTOR_DINAMICO_TESTADO_NA_VPS"
echo "=== AUTORIZACOES REAIS E BLOQUEIOS ==="
docker exec -i supabase-db psql -X -U postgres -d postgres -v ON_ERROR_STOP=1 <<'SQL'
BEGIN READ ONLY;
SELECT provider,environment,state,count(*) FROM pitacco_private.marketplace_connections_v2 GROUP BY 1,2,3 ORDER BY 1,2,3;
SELECT count(*) AS novas_99food_prontas FROM jsonb_array_elements(pitacco_private.marketplace_99food_runtime_registry_v2());
SELECT count(*) AS ifood_producao_habilitadas FROM pitacco_private.ifood_merchants WHERE enabled AND NOT test_only;
SELECT count(*) AS holds_validados FROM pg_constraint WHERE conname='multilojas_stage2_hold' AND convalidated;
SELECT (to_regprocedure('pitacco_private.marketplace_99food_prepare_held_v2(uuid,uuid,text,text,text,text)') IS NOT NULL) AS preparacao_instalada;
SELECT (to_regprocedure('pitacco_private.marketplace_99food_shared_action_gate_v2(uuid)') IS NOT NULL) AS acoes_compartilhadas_instaladas;
ROLLBACK;
SQL
echo "=== RECEPTOR ATUAL (SEM VARIAVEIS OU SEGREDOS) ==="
systemctl show pitacco-99food-production-receiver.service -p ActiveState -p SubState -p User -p Group -p DynamicUser -p MainPID
stat -c 'INBOX_UID=%u INBOX_GID=%g INBOX_MODE=%a' /var/lib/pitacco-99food-production/inbox
echo "=== ESTADO DOS SERVICOS ==="
systemctl list-units --all --no-legend 'pitacco-99food*' | awk '{print $1,$3,$4}'
echo "=== WORKFLOWS DA REVISAO ==="
gh run list --repo "$REPO" --commit "$REV" --limit 30 --json name,status,conclusion,databaseId --jq '.[]|[.name,.status,.conclusion,.databaseId]|@tsv'
echo "CANDIDATO_VERIFICADO_SEM_INSTALAR"
echo "HOMOLOGACAO_REAL_E_MIGRACAO_FINAL_REQUEREM_AUTORIZACOES_E_PORTOES_COMPROVADOS"
