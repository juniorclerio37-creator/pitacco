#!/usr/bin/env bash
# Scope: active production pilot, native 99Food logistics only.
set +x
set -euo pipefail
umask 077
REPO=juniorclerio37-creator/pitacco
REF=ec05b2f99f8e9f53132e14604ffeca5e16c21b7e
SERVICE=pitacco-99food-production-intake
S=8732707e-e0e4-47af-b930-3e7d2d9042b9
[[ $(id -u) == 0 ]]
BASE=$(systemctl show -p WorkingDirectory --value "$SERVICE.service")
[[ "$BASE" == /opt/pitacco-99food-production/v4 && ! -L "$BASE" && $(stat -c '%u:%a' "$BASE") == 0:700 ]]
systemctl is-active --quiet "$SERVICE.timer" || { echo INTAKE_TIMER_INATIVO; exit 1; }
WORK=$(mktemp -d /root/pitacco-migration/.food99-native-recovery-XXXXXX)
trap 'rm -rf -- "$WORK"' EXIT
mkdir -m 0700 "$WORK/stage"
cp -p "$BASE/"*.py "$WORK/stage/"
# Do not overwrite unrecognized local modifications or unrelated components.
while read -r file target old1 old2; do
 actual=$(git hash-object "$BASE/$file")
 if [[ "$actual" != "$target" && "$actual" != "$old1" && "$actual" != "$old2" ]]; then
   echo "REVISAO_LOCAL_DIFERENTE: $file $actual"; exit 1
 fi
 gh api "repos/$REPO/contents/infra/99food-production/$file?ref=$REF" --jq '.content' | base64 -d > "$WORK/stage/$file"
 [[ $(git hash-object "$WORK/stage/$file") == "$target" ]]
done <<'MANIFEST'
intake_worker.py 8d217ef86234aaa1b550bcc0a51f345a92377210 ec60505d90b12f3ff3927ac81bcf044339b1ee4a -
partner_reconciliation.py 3720fcbd1795e717120195c75efb703d0991b67b 9111bb0f9a5892daf95c0efd274e488c3ce4980f -
database_adapter.py 1bd22235a9a24ebf374bdac52f13f789dc874e99 d67491274292195006b7d7d6c74bea19d0836596 fdcfb81f187c0de20940a0f3713e253813d53c44
inbox.py 097a7d70e35630f044741381328a2bec7d01b6a6 52935a50eb02e866a5b6c721a4d5211de00a5731 beabb768633195a8dfc3661efe3eb6a2bf6d0dd8
MANIFEST
for file in test_intake_worker.py test_partner_reconciliation.py test_database_adapter.py test_inbox.py test_partner_queue.py; do
 gh api "repos/$REPO/contents/infra/99food-production/$file?ref=$REF" --jq '.content' | base64 -d > "$WORK/stage/$file"
done
(cd "$WORK/stage" && PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s . -p 'test_*.py' -q)
# Require the already deployed native schema and exactly the active pilot.
sql(){ docker exec -i supabase-db psql -X -w -qAt -U postgres -d postgres -v ON_ERROR_STOP=1 "$@"; }
sql <<'SQL'
BEGIN READ ONLY;
DO $check$
BEGIN
 IF NOT EXISTS(SELECT 1 FROM pitacco_private.food99_production_pilot WHERE store_id='8732707e-e0e4-47af-b930-3e7d2d9042b9' AND enabled AND cutover_at IS NOT NULL)
 OR to_regprocedure('pitacco_private.food99_production_complete_native(text,uuid,bigint,bigint)') IS NULL
 OR to_regprocedure('pitacco_private.food99_production_record_partner(text,uuid,bigint,integer,integer,bigint)') IS NULL
 OR to_regprocedure('public.pitacco_99food_partner_statuses(uuid,uuid[])') IS NULL
 THEN RAISE EXCEPTION 'SCHEMA_OU_PILOTO_REQUER_REVISAO';END IF;
END $check$;
SELECT 'SINCRONIZACAO_ANTES='||partner_status_enabled::text FROM pitacco_private.food99_production_pilot WHERE store_id='8732707e-e0e4-47af-b930-3e7d2d9042b9';
ROLLBACK;
SQL
# Serialize with existing intake. No stop/restart of the receiver or other workers.
exec 9>/run/lock/pitacco-99food-production-intake.lock
flock -w 15 9
BACKUP=$(mktemp -d /root/pitacco-migration/food99-native-recovery-backup-XXXXXX)
for file in intake_worker.py partner_reconciliation.py database_adapter.py inbox.py; do
 if ! cmp -s "$WORK/stage/$file" "$BASE/$file"; then
  cp -p "$BASE/$file" "$BACKUP/$file"
  install -m 0600 -o root -g root "$WORK/stage/$file" "$BASE/$file.new"
  mv -f "$BASE/$file.new" "$BASE/$file"
 fi
done
sql <<'SQL'
BEGIN;
SET LOCAL lock_timeout='2s';
UPDATE pitacco_private.food99_production_pilot SET partner_status_enabled=true
 WHERE store_id='8732707e-e0e4-47af-b930-3e7d2d9042b9' AND enabled AND NOT partner_status_enabled;
COMMIT;
SQL
echo SINCRONIZACAO_LOGISTICA_HABILITADA
cd "$BASE"
PYTHONDONTWRITEBYTECODE=1 python3 - <<'PY'
import sqlite3,time
from pathlib import Path
from database_adapter import Database
from provider_reader import ProductionReader
from token_renewal_host import mutation_token
from event_codec import host_codec
from plan_event import plan_event
from partner_reconciliation import reconcile_partner
from project_order import request_id
from verify_event import exact_id
db=Database()
assert db.partner_enabled() is True
rows=db.query("""SELECT coalesce(jsonb_agg(jsonb_build_object('number',o.receipt->>'external_order_number','oid',a.provider_order_id,'rid',a.request_id)),'[]'::jsonb)
 FROM public.orders o JOIN pitacco_private.food99_production_admissions a ON a.order_id=o.id AND a.store_id=o.store_id AND a.request_id=o.request_id
 WHERE o.store_id='8732707e-e0e4-47af-b930-3e7d2d9042b9' AND o.source='99food' AND o.receipt->>'environment'='production'
 AND o.receipt->>'logistics'='marketplace' AND o.receipt->'is_test'='false'::jsonb AND o.receipt->'test'='false'::jsonb AND o.receipt->'provider_sandbox'='false'::jsonb
 AND o.receipt->>'external_order_number' IN ('542004','542005','542006')""")
path=Path('/var/lib/pitacco-99food-production/inbox/production-inbox-encrypted.sqlite3')
assert path.is_file() and not path.is_symlink()
codec=host_codec()
conn=sqlite3.connect(path.as_uri()+'?mode=ro',uri=True,timeout=3)
conn.row_factory=sqlite3.Row
with mutation_token() as token:
 reader=ProductionReader(lambda:token)
 for number in ('542004','542005','542006'):
  matches=[r for r in rows if r['number']==number]
  if len(matches)!=1:
   print(number,'VINCULO_NAO_UNICO',len(matches)); continue
  r=matches[0]
  try:
   oid=exact_id(r['oid'])
   assert request_id(oid)==r['rid'] and db.admitted(oid,r['rid']) is True
   def original(kind):
    x=conn.execute("SELECT * FROM production_inbox WHERE order_id=? AND event_type=? ORDER BY provider_timestamp DESC,received_at DESC LIMIT 1",(oid,kind)).fetchone()
    if x is None:return None
    v=dict(x);v['payload']=codec.open(v['payload'],v['body_sha256']);return v
   new=original('orderNew')
   finish=original('orderFinish')
   logistics=original('deliveryStatus')
   print(number,'EVENTOS', 'finish='+str(bool(finish)), 'delivery='+str(bool(logistics)))
   trigger=finish or logistics or new
   if trigger is None:
    print(number,'SEM_EVENTO_ORIGINAL');continue
   # A fresh authenticated detail may confirm 600 using the original admitted
   # event timestamp; never synthesize a webhook or a delivery status.
   started=time.time();p=plan_event(trigger,reader)['projection'];observed=int(time.time())
   if p['mode']!='platform' or str(p['order_index'])!=number or time.time()-started>25:
    print(number,'ESCOPO_OU_TEMPO_REQUER_REVISAO');continue
   print(number,'OFICIAL',p['provider_status'])
   if p['provider_status']==600:
    outcome=db.complete_native(oid,r['rid'],trigger['provider_timestamp'],observed)
   elif logistics is not None:
    outcome=reconcile_partner(logistics,db,reader,enabled=True)['status']
   else:
    outcome='SEM_EVENTO_LOGISTICO_NAO_INFERIR_COLETA'
   print(number,'RECONCILIACAO',outcome)
  except Exception as e:
   print(number,'REVISAR',type(e).__name__)
conn.close()
PY
# Let the regular worker continue consuming authenticated future events.
flock -u 9
echo RECUPERACAO_EXECUTADA_CONFERIR_RESULTADOS_ACIMA
