#!/usr/bin/env bash
# Exact reviewed revision. Never replay old events, modify plans, rotate
# credentials or stop the public webhook/iFood. --check is read-only.
set +x
set -euo pipefail
umask 077
MODE=$1
[[ "$MODE" == --check || "$MODE" == --apply ]]
REPO=juniorclerio37-creator/pitacco
REF=2b1ca8b767de19975be31b7e90fd923f64fc2046
BASE=/opt/pitacco-99food-production/v4
ROOT=/root/pitacco-migration
P=pitacco-99food-production
[[ $(id -u) == 0 && ! -L "$BASE" && $(stat -c '%u:%a' "$BASE") == 0:700 ]]
exec 9>"$ROOT/99food-production-stage.lock"
flock -n 9
WORK=$(mktemp -d "$ROOT/.food99-platform-XXXXXX")
BACKUP=
PAUSED=0
COMMITTED=0
PATCHED=0
cleanup(){
 rc=$?
 trap - EXIT
 if [[ "$PATCHED" == 1 && "$COMMITTED" == 0 ]]; then
  while read -r file; do
   if [[ -f "$BACKUP/old/$file" ]]; then
    install -m 0600 "$BACKUP/old/$file" "$BASE/.$file.rollback"
    mv "$BASE/.$file.rollback" "$BASE/$file"
   else
    rm -f -- "$BASE/$file"
   fi
  done < "$BACKUP/files.txt"
 fi
 if [[ "$PAUSED" == 1 ]]; then
  flock -u 7 || true
  flock -u 8 || true
  systemctl start "$P-intake.timer" "$P-action.timer" || rc=1
 fi
 rm -rf -- "$WORK"
 exit "$rc"
}
trap cleanup EXIT
mkdir "$WORK/new" "$WORK/sql"
cp "$BASE"/*.py "$WORK/new/"
while read -r hash path; do
 case "$path" in
  infra/99food-production/*.py) dir="$WORK/new";;
  docs/sql/99food-production-*.sql) dir="$WORK/sql";;
  *) exit 1;;
 esac
 file=$(basename "$path")
 gh api "repos/$REPO/contents/$path?ref=$REF" --jq '.content' | base64 -d > "$dir/$file"
 [[ $(git hash-object "$dir/$file") == "$hash" ]]
 if [[ "$dir" == "$WORK/new" ]]; then printf '%s\n' "$file" >> "$WORK/files.txt"; fi
done <<'MANIFEST'
1de02ad5bbfda3523e6b5cb3ca520fe7b507c8bd docs/sql/99food-production-actions.sql
f7d67d685412c7af08b6c790a4ea28be76bd4804 docs/sql/99food-production-admission.sql
39b970379d7944ab4d73691f1502b58eb70a5f79 docs/sql/99food-production-partner-status.sql
0709433059960924f9592e1c110086eb6299fd14 infra/99food-production/admission_worker.py
1bd22235a9a24ebf374bdac52f13f789dc874e99 infra/99food-production/database_adapter.py
6f64198fd6b10f5562d2bc7b49086ca957abcc98 infra/99food-production/diagnose_native_event.py
097a7d70e35630f044741381328a2bec7d01b6a6 infra/99food-production/inbox.py
3720fcbd1795e717120195c75efb703d0991b67b infra/99food-production/partner_reconciliation.py
ab72b3107a6a70fa0496c99578ef6acc1df8b2c2 infra/99food-production/platform_financial.py
d987bc0e012a3aaf91c476679a22231ee29b3c1b infra/99food-production/platform_receipt.py
5c41fb2f0226aba05ac2c899e5e67a3a6c8fc8b5 infra/99food-production/reconcile_cancel_event.py
5c90e124a07ac2b9648ea992eec844ac955c5169 infra/99food-production/test_partner_reconciliation.py
a1776f63fdf43d92d8826bbf23b2f76236240db4 infra/99food-production/test_platform_financial.py
8ccff81654629f53a636001dad7a3c7496681e24 infra/99food-production/test_platform_receipt.py
MANIFEST
(cd "$WORK/new"; PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s . -p 'test_*.py' -q)
# Check the actual authenticated event at its original state, entirely locally.
# No receipt, raw event, order id, customer data or secret is printed.
(cd "$WORK/new"; PYTHONDONTWRITEBYTECODE=1 python3 - <<'PY'
import sqlite3,re
from event_codec import host_codec
from verify_event import decode_event
from platform_receipt import prepare_platform_receipt
db=sqlite3.connect("file:/var/lib/pitacco-99food-production/inbox/production-inbox-encrypted.sqlite3?mode=ro",uri=True)
rows=db.execute("SELECT order_id,body_sha256,payload FROM production_inbox WHERE event_type='orderNew' ORDER BY received_at DESC LIMIT 5").fetchall()
codec=host_codec()
ok=False
for i,(oid,digest,payload) in enumerate(rows,1):
    try:
        raw=codec.open(payload,digest)
        event=decode_event(raw)
        result=prepare_platform_receipt({"errno":0,"data":event["data"]},oid,raw)
        if result["receipt"] is None or result["review"]:
            print("FORMATO_REAL",i,"REVISAO",result["review"])
        else:
            r=result["receipt"]
            print("FORMATO_REAL",i,"OK","BASE_CALCULADA",r["provider_merchant_rule_basis"])
            ok=True
    except Exception as e:
        msg=str(e)
        print("FORMATO_REAL",i,"REVISAR",msg if re.fullmatch(r"[a-z_]{1,80}",msg) else type(e).__name__)
if not ok:raise SystemExit("FORMATO_REAL_NAO_CONFIRMADO_SEM_ALTERAR_PEDIDOS")
print("EVENTO_ORIGINAL_VALIDADO_SEM_REIMPORTAR")
PY
)
(cd "$WORK/new"; PYTHONDONTWRITEBYTECODE=1 python3 - <<'PY'
from database_adapter import Database
db=Database()
assert db.admission_privacy_ready()
assert db.preflight()=={"enabled":True,"orders_blocked":"false","plan_access":"ready"}
assert db.admission_enabled() is True
print("BANCO_E_PRIVACIDADE_OK")
PY
)
if [[ "$MODE" == --check ]]; then echo PRE_VALIDACAO_REAL_OK_SEM_ALTERACOES; exit 0; fi
# Never deploy an unmerged draft or an unapproved release.
gh api "repos/$REPO/pulls/367" > "$WORK/pr.json"
MERGE=$(python3 - "$WORK/pr.json" "$REF" <<'PY'
import json,sys,re
p=json.load(open(sys.argv[1]))
assert p["merged"] is True and p["base"]["ref"]=="main" and p["head"]["sha"]==sys.argv[2],"PR_EXATO_NAO_MERGEADO"
s=p["merge_commit_sha"]
assert re.fullmatch("[0-9a-f]{40}",s)
print(s)
PY
)
for target in "$REF" "$MERGE"; do
 gh api "repos/$REPO/actions/runs?head_sha=$target&per_page=100" > "$WORK/ci-$target.json"
done
python3 - "$WORK" "$REF" "$MERGE" <<'PY'
import json,sys,pathlib
w,ref,merge=sys.argv[1:]
sets=[(ref,{"99Food production verification","Pitacco — ensaio SQL com rollback integral","Pitacco Windows","Pitacco Control Center — validar e publicar","Pitacco Entregador — testes","Validar site e cardápio"}),(merge,{"Pitacco Windows","Pitacco Site — publicar painel e cardápio na Cloudflare"})]
for sha,names in sets:
    runs=json.loads((pathlib.Path(w)/("ci-"+sha+".json")).read_text())["workflow_runs"]
    for name in sorted(names):
        matched=[r for r in runs if r["name"]==name]
        if not matched or max(matched,key=lambda r:r["id"]).get("conclusion")!="success":
            raise SystemExit("CI_NAO_APROVADO: "+name)
print("CI_E_PUBLICACAO_APROVADOS")
PY
gh api "repos/$REPO/releases/latest" --jq '.name' | grep -Fq 'v0.12.71'
[[ $(systemctl show -p WorkingDirectory --value "$P-intake.service") == "$BASE" ]]
[[ $(systemctl show -p WorkingDirectory --value "$P-action.service") == "$BASE" ]]
systemctl is-active --quiet "$P-intake.timer"
systemctl is-active --quiet "$P-action.timer"
systemctl is-active --quiet "$P-receiver.service"
systemctl is-active --quiet "$P-renewal.timer"
BACKUP=$(mktemp -d "$ROOT/99food-native-platform-backup-XXXXXX")
mkdir "$BACKUP/old"
cp "$WORK/files.txt" "$BACKUP/files.txt"
while read -r f; do
 if [[ -f "$BASE/$f" ]]; then cp -a "$BASE/$f" "$BACKUP/old/$f"; fi
done < "$WORK/files.txt"
docker exec supabase-db pg_dump -U postgres -d postgres --schema-only --schema=pitacco_private --no-owner --no-privileges > "$BACKUP/private-schema.sql"
# Briefly hold only the new-order and preparation consumers; the receiver
# continues persisting signed events. Do not kill a running provider mutation.
exec 7>/run/lock/pitacco-99food-production-intake.lock
exec 8>/run/lock/pitacco-99food-production-actions.lock
PAUSED=1
systemctl stop "$P-intake.timer" "$P-action.timer"
flock -w 45 7
flock -w 45 8
# All SQL overlays commit together, preserving existing cutover and own fleet.
{
 echo 'BEGIN;'
 echo "SET LOCAL lock_timeout='2s'; SET LOCAL statement_timeout='30s';"
 cat <<'SQL'
DO $check$
BEGIN
 IF NOT EXISTS(SELECT 1 FROM pitacco_private.food99_production_pilot WHERE store_id='8732707e-e0e4-47af-b930-3e7d2d9042b9' AND enabled AND actions_enabled AND print_enabled AND delivery_enabled AND own_logistics_enabled AND NOT partner_status_enabled)
 OR EXISTS(SELECT 1 FROM pitacco_private.food99_production_admissions a JOIN public.orders o ON o.id=a.order_id WHERE o.receipt->>'logistics'='marketplace')
 OR pitacco_private.control_store_order_gate('8732707e-e0e4-47af-b930-3e7d2d9042b9'::uuid)->>'orders_blocked' IS DISTINCT FROM 'false'
 OR pitacco_private.control_store_order_gate('8732707e-e0e4-47af-b930-3e7d2d9042b9'::uuid)->>'plan_access' IS DISTINCT FROM 'ready'
 THEN RAISE EXCEPTION '99FOOD_NATIVE_PREFLIGHT_BLOCKED';END IF;
END $check$;
SQL
 for f in 99food-production-admission.sql 99food-production-actions.sql 99food-production-partner-status.sql; do
  sed -e '/^begin;$/d' -e '/^commit;$/d' "$WORK/sql/$f"
 done
 cat <<'SQL'
DO $check$
BEGIN
 IF has_function_privilege('authenticated','pitacco_private.food99_production_admit(uuid,uuid,text,bigint,jsonb)','EXECUTE')
 OR has_function_privilege('service_role','pitacco_private.food99_production_complete_native(text,uuid,bigint,bigint)','EXECUTE')
 THEN RAISE EXCEPTION '99FOOD_PRIVILEGE_CHECK';END IF;
 UPDATE pitacco_private.food99_production_pilot SET partner_status_enabled=true
 WHERE store_id='8732707e-e0e4-47af-b930-3e7d2d9042b9' AND enabled AND NOT partner_status_enabled;
 IF NOT FOUND THEN RAISE EXCEPTION '99FOOD_NATIVE_GATE_NOT_SET';END IF;
END $check$;
COMMIT;
SQL
} > "$WORK/native.sql"
sed 's/^COMMIT;$/ROLLBACK;/' "$WORK/native.sql" | docker exec -i supabase-db psql -X -w -q -U postgres -d postgres -v ON_ERROR_STOP=1
echo ENSAIO_SCHEMA_REAL_ROLLBACK_OK
PATCHED=1
while read -r f; do
 install -m 0600 "$WORK/new/$f" "$BASE/.$f.next"
 mv "$BASE/.$f.next" "$BASE/$f"
done < "$WORK/files.txt"
# Do not roll back installed code after an uncertain database commit. Preserve
# consumers and report the failure for read-only reconciliation instead.
COMMITTED=1
docker exec -i supabase-db psql -X -w -q -U postgres -d postgres -v ON_ERROR_STOP=1 < "$WORK/native.sql"
flock -u 7
flock -u 8
systemctl start "$P-intake.timer" "$P-action.timer"
PAUSED=0
systemctl is-active --quiet "$P-intake.timer"
systemctl is-active --quiet "$P-action.timer"
echo 99FOOD_NATIVA_ONLINE_ATIVADA_NOVOS_PEDIDOS
echo ENTREGA_PROPRIA_PRESERVADA_SEM_REIMPORTAR_SEM_ALTERAR_PLANOS
echo CONFIRMACAO_DE_NOVO_PEDIDO_REAL_NECESSARIA
