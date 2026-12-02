#!/usr/bin/env bash
# Run only in a disposable worktree. No deployment and no production DB connections.
set -Eeuo pipefail
cd "$(dirname "$0")/.."
if [[ -n "${DATABASE_URL:-}" ]]; then
  echo "ABORTADO: remova DATABASE_URL antes de validar." >&2; exit 1
fi
export PITACCO_WEB_ONLY=1
DB="pitacco-validation-$(date +%s)-$$"
PASSWORD="$(python3 -c 'import secrets;print(secrets.token_hex(24))')"
CREATED=0
cleanup(){
  local result=$?
  if (( CREATED )); then docker rm -fv "$DB" >/dev/null 2>&1 || true; fi
  unset PASSWORD DATABASE_URL
  if (( result )); then echo "=== VALIDACAO INTERROMPIDA: codigo $result ===" >&2; fi
}
trap cleanup EXIT
echo "=== REVISAO ==="
git log -1 --oneline
node --version
echo "=== CONTRATOS E FUNCOES ==="
node --test tests/assisted-menu-contract.test.mjs tests/firebase-managed-account.test.mjs tests/provider-candidates.test.mjs tests/asaas-managed-rotation.test.mjs tests/ifood-candidate-coverage.test.mjs tests/courier-push.test.mjs tests/owner-push-readiness.test.mjs tests/integration-hub.test.mjs
echo "=== RESTAURACAO E NAVEGACAO ==="
python3 -X utf8 revisions/0.12/restore.py
node --test web/tests/merchant-navigation.test.mjs
echo "=== BANCO ISOLADO ==="
docker run -d --name "$DB" --shm-size=256m -e POSTGRES_PASSWORD="$PASSWORD" -p 127.0.0.1::5432 postgres:17 >/dev/null
CREATED=1
READY=0
for i in $(seq 1 90); do
  if docker exec "$DB" pg_isready -h 127.0.0.1 -p 5432 -U postgres >/dev/null 2>&1; then READY=1; break; fi
  sleep 2
done
if [[ "$READY" != 1 ]]; then docker logs --tail 40 "$DB"; exit 1; fi
PORT="$(docker port "$DB" 5432/tcp | sed -n 's/^127\.0\.0\.1://p')"
[[ "$PORT" =~ ^[0-9]+$ ]]
npm ci --prefix web/tests/backend
npm install --prefix web/tests/backend --no-save --package-lock=false pg@8.16.3
DATABASE_URL="postgresql://postgres:$PASSWORD@127.0.0.1:$PORT/postgres" node web/tests/backend/run.mjs
docker rm -fv "$DB" >/dev/null
CREATED=0
echo "=== COMPILACAO LOJISTA ==="
bash scripts/build-cloudflare.sh
echo "=== COMPILACAO CONTROL CENTER ==="
bash scripts/build-admin-cloudflare.sh
test -s web/dist/app/index.html
test -s web/dist-admin/index.html
echo "=== VALIDACAO CONJUNTA CONCLUIDA ==="
echo "Nenhuma publicacao em producao."
