#!/usr/bin/env bash
# Staging only. Upload versions without deploying traffic or changing routes.
set -euo pipefail
umask 077
BASE=/root/pitacco-migration
REV=8cdc24893d77df298cba115efef5f2bde3a4235b
OLD=$(cat "$BASE/frontend-release-path.txt")
NATIVE=$(cat "$BASE/native-release-path.txt")
COURIER=$(cat "$BASE/courier-web-release-path.txt")
PREVIOUS_WORKER=$(cat "$BASE/courier-worker-release-path.txt")
sha256sum -c "$BASE/frontend-release.sha256"
sha256sum -c "$BASE/pitacco-courier-web-release.sha256"
test -f "$BASE/check-all-workers.py"
git -C "$OLD" cat-file -e "$REV^{commit}"
NODE=""
while IFS= read -r file; do
 if [ "$("$file" --version 2>/dev/null || true)" = "v24.22.1" ]; then
  NODE="$file"; break
 fi
done < <(find /opt /usr/local /root -maxdepth 8 -name node_modules -prune -o -path '*/bin/node' -type f -print 2>/dev/null)
test -n "$NODE"
export PATH="$(dirname "$NODE"):$PATH"
node --version
npm --version
cd /opt/pitacco-supabase
test "$(docker compose exec -T db psql -U postgres -d postgres -At -c 'SELECT count(*) FROM cron.job WHERE active')" = 0
export PITACCO_MODERN_KEY=$(docker compose exec -T api-gw printenv SUPABASE_PUBLISHABLE_KEY)
export PITACCO_MIGRATION_ANON=$(docker compose exec -T functions printenv SUPABASE_ANON_KEY)
export VITE_SUPABASE_URL=https://api.pitacco.com.br
export VITE_SUPABASE_ANON_KEY="$PITACCO_MODERN_KEY"
export PITACCO_WEB_ONLY=1
case "$PITACCO_MODERN_KEY" in sb_publishable_*) ;; *) echo "Chave publica invalida"; exit 1;; esac
NEXT=$(mktemp -d "$BASE/download-release-XXXXXX")
git -C "$OLD" worktree add --detach "$NEXT" "$REV"
cd "$NEXT"
echo "=== TESTES DO DOWNLOAD WINDOWS ==="
node --test revisions/0.12/web/tests/windowsPublicDownload.test.mjs
echo "=== COMPILAR PORTAL LOJISTA ==="
cp "$OLD/wrangler.jsonc" "$OLD/wrangler.admin.jsonc" .
python3 - "$OLD" "$NEXT" <<'PY'
from pathlib import Path
import sys
old,new=map(Path,sys.argv[1:])
(new/"preparar-vps.py").write_text((old/"preparar-vps.py").read_text().replace(str(old),str(new)))
with (new/"revisions/0.12/restore.py").open("a") as f:
    f.write('\nsubprocess.run([sys.executable,"preparar-vps.py"],check=True)\n')
PY
bash scripts/build-cloudflare.sh
mkdir -p web/dist-admin
cp -a "$OLD/web/dist-admin/." web/dist-admin/
echo "=== TESTES DO ENTREGADOR ==="
cp -a "$NATIVE/entregador/." entregador/
for file in acesso.html app-update.mjs app-update.test.mjs; do
 git show "$REV:entregador/$file" > "entregador/$file"
done
python3 - <<'PY'
from pathlib import Path
import os
p=Path("entregador/acesso.html")
p.write_text(p.read_text().replace("https://mdevzehqcpcgxspwbiyz.supabase.co",os.environ["VITE_SUPABASE_URL"]).replace("sb_publishable_JLIp1y5II26GrztrKDNIyQ_ryETrCuj",os.environ["PITACCO_MODERN_KEY"]))
PY
node --test --test-reporter=tap entregador/*.test.mjs > "$NEXT/courier-tests.log" 2>&1 || { grep -A 15 '^not ok' "$NEXT/courier-tests.log" | cut -c 1-300 || true; tail -n 12 "$NEXT/courier-tests.log"; exit 1; }
tail -n 10 "$NEXT/courier-tests.log"
echo "=== REEMPACOTAR WORKERS ==="
OUT="$NEXT/courier-web"
WORKER="$NEXT/courier-worker"
mkdir -p "$OUT" "$WORKER"
cp -a "$COURIER/." "$OUT/"
cp entregador/acesso.html entregador/app-update.mjs "$OUT/"
cp "$PREVIOUS_WORKER/wrangler.jsonc" "$WORKER/"
python3 - "$OUT" "$WORKER" "$PREVIOUS_WORKER" <<'PY'
from pathlib import Path
import sys,json,os
out,worker,previous=map(Path,sys.argv[1:])
code=(previous/"worker.mjs").read_text()
assert code.startswith("const assets=")
i=code.index("\nexport default")
original=json.loads(code[len("const assets="):i].strip().removesuffix(";"))
assets=dict(original)
for name in ("acesso.html","app-update.mjs"):
    assert "/"+name in assets
    assets["/"+name]=(out/name).read_text()
assert set(assets)==set(original)
assert "api.pitacco.com.br" in assets["/config.mjs"]
assert "mdevzehqcpcgxspwbiyz.supabase.co" not in json.dumps(assets)
(worker/"worker.mjs").write_text("const assets="+json.dumps(assets)+";\n"+code[i+1:])
for folder in ("web/dist","web/dist-admin"):
    root=Path(folder)
    assert (root/"index.html").is_file()
    files=[p.read_bytes() for p in root.rglob("*") if p.is_file() and p.suffix in (".js",".mjs",".json",".html",".css")]
    assert any(b"api.pitacco.com.br" in f for f in files)
    assert any(os.environ["PITACCO_MODERN_KEY"].encode() in f for f in files)
    assert not any(b"mdevzehqcpcgxspwbiyz.supabase.co" in f or b"sb_publishable_JLIp1y5II26GrztrKDNIyQ_ryETrCuj" in f for f in files)
    print(folder,": API e chave publica OK")
PY
node --check "$WORKER/worker.mjs"
(
 cd "$WORKER"
 node --input-type=module <<'JS'
import assert from 'node:assert/strict';
import worker from './worker.mjs';
const base='https://entregador.pitacco.com.br';
for(const path of ['/','/painel.html','/config.mjs','/app-update.mjs']){
 const r=await worker.fetch(new Request(base+path));
 assert.equal(r.status,200);
 assert.equal(r.headers.get('cache-control'),'no-store');
 assert.equal(r.headers.get('x-frame-options'),'DENY');
}
const r=await worker.fetch(new Request(base+'/gestao.html'));
assert.equal(r.status,302);
assert.equal(r.headers.get('location'),'https://app.pitacco.com.br/app/');
console.log('Worker entregador: OK');
JS
)
tar -czf "$NEXT/pitacco-site-release.tar.gz" -C web/dist .
tar -czf "$NEXT/pitacco-courier-web-release.tar.gz" -C "$OUT" .
echo "=== SIMULAR ENVIOS ==="
npx --yes wrangler@4.162.0 versions upload --config wrangler.jsonc --keep-vars --dry-run --outdir "$NEXT/site-dry-run"
(cd "$WORKER"; npx --yes wrangler@4.162.0 versions upload --config wrangler.jsonc --dry-run --outdir "$NEXT/courier-dry-run")
echo "=== ENVIAR VERSOES SEM ATIVAR ==="
export CLOUDFLARE_ACCOUNT_ID=f6dc4301a05e5b950e9766e68354f1ac
if [ -z "${CLOUDFLARE_API_TOKEN:-}" ]; then
 read -rsp "Token API Cloudflare: " CLOUDFLARE_API_TOKEN < /dev/tty
 echo
fi
export CLOUDFLARE_API_TOKEN
test -n "$CLOUDFLARE_API_TOKEN"
trap 'unset CLOUDFLARE_API_TOKEN' EXIT
python3 "$BASE/check-all-workers.py"
npx --yes wrangler@4.162.0 versions upload --config wrangler.jsonc --keep-vars --tag pitacco-vps-downloads --message "Downloads Windows atualizados no portal" 2>&1 | tee "$NEXT/site-version-upload.log"
(cd "$WORKER"; npx --yes wrangler@4.162.0 versions upload --config wrangler.jsonc --tag pitacco-vps-downloads --message "Download Android oficial atualizado" 2>&1 | tee "$NEXT/courier-version-upload.log")
python3 "$BASE/check-all-workers.py"
python3 - "$NEXT" <<'PY'
import sys,re,json
from pathlib import Path
p=Path(sys.argv[1]); versions={}
for name in ("site","courier"):
    ids=re.findall(r"Worker Version ID:\s*([0-9a-f-]{36})",(p/(name+"-version-upload.log")).read_text())
    assert len(ids)==1,name
    versions[name]=ids[0]
(p/"versions.json").write_text(json.dumps(versions,indent=2))
print(json.dumps(versions,indent=2))
PY
echo "=== REGISTRAR PACOTES ==="
SAVE="$NEXT/previous-packages"
mkdir "$SAVE"
for file in frontend-release-path.txt courier-web-release-path.txt courier-worker-release-path.txt frontend-release.sha256 pitacco-courier-web-release.sha256 pitacco-site-release.tar.gz pitacco-courier-web-release.tar.gz; do
 cp "$BASE/$file" "$SAVE/"
done
cp "$NEXT/pitacco-site-release.tar.gz" "$BASE/pitacco-site-release.tar.gz"
cp "$NEXT/pitacco-courier-web-release.tar.gz" "$BASE/pitacco-courier-web-release.tar.gz"
sha256sum "$BASE/pitacco-site-release.tar.gz" "$BASE/pitacco-admin-release.tar.gz" > "$BASE/frontend-release.sha256"
sha256sum "$BASE/pitacco-courier-web-release.tar.gz" > "$BASE/pitacco-courier-web-release.sha256"
sha256sum -c "$BASE/frontend-release.sha256"
sha256sum -c "$BASE/pitacco-courier-web-release.sha256"
printf '%s\n' "$NEXT" > "$BASE/frontend-release-path.txt"
printf '%s\n' "$OUT" > "$BASE/courier-web-release-path.txt"
printf '%s\n' "$WORKER" > "$BASE/courier-worker-release-path.txt"
cp "$NEXT/site-version-upload.log" "$BASE/site-version-upload.log"
cp "$NEXT/courier-version-upload.log" "$BASE/courier-version-upload.log"
echo "=== DOWNLOADS PREPARADOS ==="
echo "Workers enviados; nenhuma troca de trafego."
echo "Instaladores nativos ainda dependem de compilacao e assinatura."
