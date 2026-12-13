#!/usr/bin/env bash
# Deploy isolated V4 services only; keep all production gates disabled.
set +x
set -euo pipefail
umask 077
REF=c837196b01b61b5a8f5f8ca9e037ad9c505eeb95
REPO=juniorclerio37-creator/pitacco
ROOT=/root/pitacco-migration
BASE=/opt/pitacco-99food-production
TARGET="$BASE/v4"
[[ $(id -u) == 0 && -d "$BASE/v2" && ! -L "$BASE/v2" && ! -L "$BASE" ]]
exec 9>"$ROOT/99food-production-stage.lock"
flock -n 9
for name in intake action renewal courier logistics; do
 for kind in service timer; do
  if systemctl is-active --quiet "pitacco-99food-production-$name.$kind"; then echo ACTIVE_PRODUCTION_WORKER_BLOCKED; exit 1; fi
 done
done
[[ ! -e "$TARGET" && ! -L "$TARGET" ]]
WORK=$(mktemp -d "$ROOT/.food99-v4-XXXXXX")
trap 'rm -rf -- "$WORK"' EXIT
mkdir -m 0700 "$WORK/new"
while read -r hash path; do
 case "$path" in infra/99food-production/*.py|docs/sql/99food-production-own-journal.sql|docs/sql/99food-production-own-completion.sql) ;; *) exit 1;; esac
 dest="$WORK/new/${path##*/}"
 gh api "repos/$REPO/contents/$path?ref=$REF" --jq '.content' | base64 -d > "$dest"
 [[ $(git hash-object "$dest") == "$hash" ]]
done <<'MANIFEST'
9ec7e84548ad059d732a929b74403c81319bd71d infra/99food-production/action_worker.py
4f25ef730d1db88e09d0398e73d4491200709f09 infra/99food-production/admission_worker.py
d9624d3b0e27e64cec0c599e61bf7dbcc85ec8a4 infra/99food-production/cache_current_token.py
d18174e080e20a6bf6bbae086d9166121d9cbd39 infra/99food-production/cancel_reconciliation.py
0b31df2649ce63657794fba41ae806895625df48 infra/99food-production/courier_api.py
9bd0dd37750871589b7f3d6102c0654858d33813 infra/99food-production/courier_code_adapter.py
e3870a7899cf7388804f65df5516d46cb906b541 infra/99food-production/courier_service.py
fdcfb81f187c0de20940a0f3713e253813d53c44 infra/99food-production/database_adapter.py
5f2a9bdffb64b772f0919a8881abf04fae85beac infra/99food-production/event_codec.py
beabb768633195a8dfc3661efe3eb6a2bf6d0dd8 infra/99food-production/inbox.py
ec60505d90b12f3ff3927ac81bcf044339b1ee4a infra/99food-production/intake_worker.py
83d263e08fcc8a399a0a69218c5cc160df260d8c infra/99food-production/logistics_worker.py
06fdb3fa6e2f16f33c227d582455864330f369a5 infra/99food-production/order_actions.py
f4f0753443e83985a857f3bec2feb419a882be8b infra/99food-production/own_delivery_executor.py
ad39ecaed7e59ed82252ba1017350880bfecc955 infra/99food-production/own_delivery_plan.py
4788f99b4b14ad774c28a0fc04454ef77e7ad055 infra/99food-production/partner_logistics.py
9111bb0f9a5892daf95c0efd274e488c3ce4980f infra/99food-production/partner_reconciliation.py
4c2369725ff38e78046a7b9e5fd880152ae7b257 infra/99food-production/partner_snapshot.py
a7d5454e788e5886f2b2034328f65741278de2e7 infra/99food-production/pitacco_receipt.py
e4cb0f4c6d44af2b1da1a50134cbb6fd26e50117 infra/99food-production/plan_event.py
a2a1ce445760727c80f8a7367d72922401a2f70b infra/99food-production/project_order.py
47fd8b9100d63abe6c04a5dce44727b496624c64 infra/99food-production/provider_reader.py
6bf2594799a81f503f557ba1fecc43d193327b15 infra/99food-production/provider_writer.py
47537282b0b99a188d6c98c8286cb2df4e4bd11e infra/99food-production/receiver.py
92b0512e67b922dbdcf762becf6b2344505a1a9b infra/99food-production/receiver_service.py
9b9b64d1a1c82a8e47016353e642510f108a1a55 infra/99food-production/reconcile_cancel_event.py
96ace8bf24d3ca3a6a35ccaf5accca044b7e3fef infra/99food-production/test_action_worker.py
5b36ec6a51275e0aa0182b0edef3dcd11fa093f0 infra/99food-production/test_admission_worker.py
7e98137e8a68f25d62c0c697f78421e1a30a2157 infra/99food-production/test_cancel_queue.py
9e97603a56a1ac0eecece976bdc3bec5d0494686 infra/99food-production/test_courier_api.py
318ffe00d3006f6e35d9d7f096f6228df06f40a4 infra/99food-production/test_courier_code_adapter.py
0feeb732a6fb312d2f34832abdc8bc32bceef55a infra/99food-production/test_database_adapter.py
bbad7b16e54741adeff341ad0a4d70d7bf223129 infra/99food-production/test_event_codec.py
ca9513f39519ecb2a001f0a1844cb009a983df5a infra/99food-production/test_inbox.py
9162a877f84f8a0c4ddf4c82e006c9e391cb4b4f infra/99food-production/test_intake_worker.py
0b0ec1f82688340414023482e8ec593bcc9eee76 infra/99food-production/test_logistics_worker.py
d9ed75002348ec7be7b4cc17dcd223668662164d infra/99food-production/test_order_actions.py
70ba7a34e112e3b16762e50b35952f82fd1aa7bb infra/99food-production/test_own_delivery_executor.py
fdb1c2436834fdfc64fdd4e441e5c5ee39480409 infra/99food-production/test_own_delivery_plan.py
b2b5419c65820a769f9110fc4a27d56c88e1536f infra/99food-production/test_partner_logistics.py
cc0d196c68b45fb859ab808462d153a3264277e6 infra/99food-production/test_partner_queue.py
d0036bbdc043f1b1c0353fc5afe368fa66e84a66 infra/99food-production/test_partner_reconciliation.py
c7ca7954b00fa69157da0ee74fda252605f94080 infra/99food-production/test_partner_snapshot.py
5be61d63937aa0307653c796dcb1d5a8c6eb7e84 infra/99food-production/test_pitacco_receipt.py
7accdb18ae817ccf4629d8c0c3c999c13cec4ef0 infra/99food-production/test_plan_event.py
4ff50801c770b15f9c6d81747e3de7dec5d70093 infra/99food-production/test_project_order.py
8e101c1c31cd01d3a85e86ccb71c0dcdb1574f04 infra/99food-production/test_provider_writer.py
0133cb5fd1360f8a83ab80b7da8253e094cb25ba infra/99food-production/test_receiver.py
1b740d786f33d438ba3d382ac72d1d5e310ed27e infra/99food-production/test_reconcile_cancel_event.py
94b357373c61aa469151caa13fa463775c368fce infra/99food-production/test_token_renewal.py
4b0ddc2f88d76efcb0950c88081b94f5342e30c0 infra/99food-production/test_verify_event.py
4210265128542c8532c63e3426caf98b890ceb4c infra/99food-production/token_reader.py
76ad2e6bfdd0e3a6fb9100267945aa6c318c5707 infra/99food-production/token_renewal.py
978c5f46bd6b77c21e87dee37b8c6509f2b28c99 infra/99food-production/token_renewal_host.py
991ceaa256c920ad90e51c19711f92f004423f2d infra/99food-production/verify_event.py
ae222830d4112bcd9e17eb48404836acc82b394d docs/sql/99food-production-own-journal.sql
9444e7f3405a2203edf26e483e2ff677507fef74 docs/sql/99food-production-own-completion.sql
MANIFEST
(cd "$WORK/new"; PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s . -p 'test_*.py' -q)
gh api "repos/$REPO/actions/runs?head_sha=$REF&event=pull_request&per_page=100" > "$WORK/ci.json"
python3 - "$WORK/ci.json" <<'PY'
import json,sys
runs=json.load(open(sys.argv[1]))["workflow_runs"]
required={"99Food production verification","Pitacco — ensaio SQL com rollback integral","Validar site e cardápio","Pitacco Windows","Pitacco Control Center — validar e publicar","Pitacco Entregador — testes"}
for name in sorted(required):
    matches=[r for r in runs if r["name"]==name]
    if not matches or max(matches,key=lambda r:r["id"]).get("conclusion")!="success":
        raise SystemExit("CI_NAO_APROVADO: "+name)
print("CI_V4_REVISAO_EXATA_OK")
PY
# Read-only preflight: do not modify plan, gates, existing orders or token.
docker exec -i supabase-db psql -X -w -q -U postgres -d postgres -v ON_ERROR_STOP=1 <<'SQL'
BEGIN READ ONLY;
DO $check$
BEGIN
 IF NOT EXISTS(SELECT 1 FROM pitacco_private.food99_production_pilot WHERE store_id='8732707e-e0e4-47af-b930-3e7d2d9042b9')
 OR EXISTS(SELECT 1 FROM pitacco_private.food99_production_pilot WHERE enabled OR actions_enabled OR print_enabled OR delivery_enabled OR partner_status_enabled OR own_logistics_enabled)
 OR to_regclass('pitacco_private.food99_production_own_journal') IS NULL
 OR to_regprocedure('public.pitacco_courier_session_ready()') IS NULL
 THEN RAISE EXCEPTION '99FOOD_V3_SCHEMA_OR_GATES';END IF;
 IF pitacco_private.control_store_order_gate('8732707e-e0e4-47af-b930-3e7d2d9042b9'::uuid)->>'orders_blocked' IS DISTINCT FROM 'false'
 OR pitacco_private.control_store_order_gate('8732707e-e0e4-47af-b930-3e7d2d9042b9'::uuid)->>'plan_access' IS DISTINCT FROM 'ready'
 THEN RAISE EXCEPTION '99FOOD_COMMERCIAL_GATE_REVIEW_NO_PLAN_CHANGE';END IF;
END $check$;
ROLLBACK;
SQL
(cd "$WORK/new"; PYTHONDONTWRITEBYTECODE=1 python3 - <<'PY'
from token_renewal_host import HostRenewal
import time
remaining=HostRenewal().inspect()["expiry"]-int(time.time())
print("TOKEN_SEGUNDOS_RESTANTES="+str(remaining))
PY
)
# Rehearse exactly the two compatible logistics SQL overlays before commit.
# Preserve existing production gates, all sandbox tables, and all real orders.
BACKUP=$(mktemp -d "$ROOT/99food-production-v4-backup-XXXXXX")
docker exec supabase-db pg_dump -U postgres -d postgres --schema-only --schema=pitacco_private --no-owner --no-privileges > "$BACKUP/private-schema.sql"
{
 echo 'BEGIN;'
 echo "SET LOCAL lock_timeout='2s'; SET LOCAL statement_timeout='45s';"
 for f in 99food-production-own-journal.sql 99food-production-own-completion.sql; do
  sed -e '/^begin;$/d' -e '/^commit;$/d' "$WORK/new/$f"
 done
 cat <<'SQL'
DO $check$
BEGIN
 IF EXISTS(SELECT 1 FROM pitacco_private.food99_production_pilot WHERE enabled OR actions_enabled OR print_enabled OR delivery_enabled OR partner_status_enabled OR own_logistics_enabled)
 OR EXISTS(SELECT 1 FROM pitacco_private.food99_production_admissions)
 OR EXISTS(SELECT 1 FROM pitacco_private.food99_production_actions)
 OR EXISTS(SELECT 1 FROM pitacco_private.food99_production_own_journal)
 OR has_function_privilege('authenticated','pitacco_private.food99_prod_ready_departed(uuid,uuid)','EXECUTE')
 THEN RAISE EXCEPTION '99FOOD_PRODUCTION_V4_POSTCHECK_FAILED'; END IF;
END $check$;
COMMIT;
SQL
} > "$WORK/logistics.sql"
sed 's/^COMMIT;$/ROLLBACK;/' "$WORK/logistics.sql" | docker exec -i supabase-db psql -X -w -q -U postgres -d postgres -v ON_ERROR_STOP=1
echo ENSAIO_LOGISTICA_V4_ROLLBACK_OK
docker exec -i supabase-db psql -X -w -q -U postgres -d postgres -v ON_ERROR_STOP=1 < "$WORK/logistics.sql"
# Install separate version, retain V3 and existing receiver.
install -d -o root -g root -m 0700 "$TARGET"
for f in "$WORK/new/"*.py; do install -o root -g root -m 0600 "$f" "$TARGET/"; done
cat > "$WORK/pitacco-99food-production-courier.service" <<'UNIT'
[Unit]
Description=Pitacco 99Food production courier (disabled)
After=network-online.target docker.service
[Service]
Type=simple
User=root
Group=root
WorkingDirectory=/opt/pitacco-99food-production/v4
Environment=PYTHONDONTWRITEBYTECODE=1
Environment=PITACCO_99FOOD_PRODUCTION_COURIER_ENABLED=false
ExecStart=/usr/bin/python3 /opt/pitacco-99food-production/v4/courier_service.py
UMask=0077
NoNewPrivileges=yes
PrivateTmp=yes
Restart=no
UNIT
cat > "$WORK/pitacco-99food-production-renewal.service" <<'UNIT'
[Unit]
Description=Pitacco 99Food production renewal (disabled)
After=network-online.target
[Service]
Type=oneshot
User=root
WorkingDirectory=/opt/pitacco-99food-production/v4
Environment=PYTHONDONTWRITEBYTECODE=1
Environment=PITACCO_99FOOD_PRODUCTION_RENEWAL_ENABLED=false
ExecStart=/usr/bin/python3 /opt/pitacco-99food-production/v4/token_renewal_host.py
UMask=0077
NoNewPrivileges=yes
TimeoutStartSec=60
UNIT
cat > "$WORK/pitacco-99food-production-renewal.timer" <<'UNIT'
[Unit]
Description=Pitacco 99Food production token renewal timer (not enabled)
[Timer]
OnActiveSec=2s
OnUnitInactiveSec=35s
AccuracySec=1s
[Install]
WantedBy=timers.target
UNIT
cat > "$WORK/pitacco-99food-production-logistics.service" <<'UNIT'
[Unit]
Description=Pitacco 99Food production logistics (disabled)
After=docker.service
[Service]
Type=oneshot
User=root
WorkingDirectory=/opt/pitacco-99food-production/v4
Environment=PYTHONDONTWRITEBYTECODE=1
Environment=PITACCO_99FOOD_PRODUCTION_LOGISTICS_ENABLED=false
ExecStart=/usr/bin/python3 /opt/pitacco-99food-production/v4/logistics_worker.py once
UMask=0077
NoNewPrivileges=yes
TimeoutStartSec=90
UNIT
cat > "$WORK/pitacco-99food-production-logistics.timer" <<'UNIT'
[Unit]
Description=Pitacco 99Food production logistics timer (not enabled)
[Timer]
OnActiveSec=2s
OnUnitInactiveSec=2s
AccuracySec=250ms
[Install]
WantedBy=timers.target
UNIT
systemd-analyze verify "$WORK"/pitacco-99food-production-*
for f in "$WORK"/pitacco-99food-production-*; do
 [[ ! -e "/etc/systemd/system/${f##*/}" && ! -L "/etc/systemd/system/${f##*/}" ]]
 install -o root -g root -m 0644 "$f" /etc/systemd/system/
done
# The existing order workers retain their timer and service identity; use
# the same V4 adapter and token generation lock as courier and renewal.
for type in intake action; do
 dir="/etc/systemd/system/pitacco-99food-production-$type.service.d"
 conf="$dir/90-v4.conf"
 [[ ! -e "$conf" && ! -L "$conf" ]]
 install -d -m 0755 "$dir"
 cat > "$WORK/$type.conf" <<UNIT
[Service]
WorkingDirectory=/opt/pitacco-99food-production/v4
ExecStart=
ExecStart=/usr/bin/python3 /opt/pitacco-99food-production/v4/${type}_worker.py once
UNIT
 install -m 0644 "$WORK/$type.conf" "$conf"
done
systemctl daemon-reload
for type in intake action; do
 [[ $(systemctl show -p WorkingDirectory --value "pitacco-99food-production-$type.service") == "$TARGET" ]]
done
systemctl start pitacco-99food-production-courier.service
ok=false
for i in $(seq 1 20); do
 code=$(curl -sS --max-time 2 -o "$WORK/probe.json" -w '%{http_code}' -H 'Origin: https://entregador.pitacco.com.br' -H 'Content-Type: application/json' --data-binary '{}' http://127.0.0.1:18797/99food/production/courier 2>/dev/null) || true
 if [[ "$code" == 503 ]] && python3 - "$WORK/probe.json" <<'PY'
import json,sys
assert json.load(open(sys.argv[1]))=={"status":"disabled"}
PY
 then ok=true;break;fi
 sleep .25
done
if [[ "$ok" != true ]]; then systemctl stop pitacco-99food-production-courier.service;echo COURIER_LOCAL_NAO_VALIDADO;exit 1;fi
echo COURIER_LOCAL_DESABILITADO_OK
# Read-only public route probe. If missing, report without modifying tunnel.
code=$(curl -sS --max-time 8 -o "$WORK/public.json" -w '%{http_code}' -H 'Origin: https://entregador.pitacco.com.br' -H 'Content-Type: application/json' --data-binary '{}' https://api.pitacco.com.br/99food/production/courier) || true
if [[ "$code" == 503 ]] && python3 - "$WORK/public.json" <<'PY'
import json,sys
assert json.load(open(sys.argv[1]))=={"status":"disabled"}
PY
then echo COURIER_HTTPS_DESABILITADO_OK
else echo "COURIER_HTTPS_PENDENTE_HTTP=${code:-000}";fi
echo 99FOOD_V4_INSTALADA_DESABILITADA
echo V3_PRESERVADA_SEM_REFRESH_SEM_PEDIDOS_SEM_MUDAR_PLANO
