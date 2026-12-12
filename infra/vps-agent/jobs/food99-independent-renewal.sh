#!/bin/bash
set -euo pipefail
umask 077
REF=d2333f7ed91a13037e83063ec2de6f7fcb000baa
BROKER_REF=26a03e6f29da00b448835abe44009333c5e8d3d2
BASE=/root/pitacco-migration/99food-release-1ElURc/pacote
BROKER=/usr/local/libexec/pitacco-vps-broker
UNIT=/etc/systemd/system/pitacco-99food-sandbox-upkeep.service
DROP=/etc/systemd/system/pitacco-99food-sandbox-cycle.service.d/90-independent-upkeep.conf
STAGE=$(mktemp -d /root/pitacco-migration/food99-independent-XXXXXX)
BACKUP=$(mktemp -d /root/pitacco-migration/backup-food99-independent-XXXXXX)
CHANGED=0
SUCCESS=0
FILES=(scripts/99food-sandbox-cycle.mjs scripts/99food-sandbox-token-upkeep.mjs supabase/functions/_shared/99food-sandbox-token-upkeep.mjs)
db(){ docker exec -i supabase-db psql -X -w -U postgres -d postgres -v ON_ERROR_STOP=1 "$@"; }
cleanup(){
 rc=$?
 trap - EXIT
 set +e
 if [[ "$CHANGED" == 1 && "$SUCCESS" == 0 ]]; then
  failed=0
  # The order host lock is still held; the new upkeep service has not been
  # started during the installation. Restore exact prior runtime files.
  rm -f -- "$UNIT" "$DROP" || failed=1
  for f in "${FILES[@]}"; do cp -a "$BACKUP/$f" "$BASE/$f" || failed=1; done
  cp -a "$BACKUP/broker" "$BROKER" || failed=1
  db < "$BACKUP/rollback.sql" || failed=1
  systemctl daemon-reload || failed=1
  if [[ "$failed" == 0 ]]; then echo ROLLBACK_APLICADO; else echo ROLLBACK_INCOMPLETO; rc=1; fi
 fi
 rm -rf -- "$STAGE"
 echo "BACKUP: $BACKUP"
 exit "$rc"
}
trap cleanup EXIT
for c in gh git node flock systemctl systemd-analyze docker python3; do command -v "$c" >/dev/null; done
NODE=$(command -v node)
[[ "$NODE" =~ ^/[A-Za-z0-9_./-]+$ && -x "$NODE" ]]
[[ -d "$BASE/scripts" && ! -L "$BASE/scripts" ]]
fetch(){
 local ref=$1 hash=$2 f=$3 dest=$4
 mkdir -p "$(dirname "$dest")"
 gh api "repos/juniorclerio37-creator/pitacco/contents/$f?ref=$ref" --jq '.content' | base64 -d > "$dest"
 [[ $(git hash-object "$dest") == "$hash" ]]
}
while read -r hash f; do
 fetch "$REF" "$hash" "$f" "$STAGE/$f"
 if [[ "$f" == *.mjs ]]; then node --check "$STAGE/$f"; fi
done <<'FILES'
2d106d278225bee27aa459dbee561c90f8ca66d4 docs/sql/99food-sandbox-overlap-close.sql
a5e183274b6d2248dd0ddda5d22783045d028a65 scripts/99food-sandbox-cycle.mjs
d2df081e5e25bb9134dcffce21f556c5d8276459 scripts/99food-sandbox-token-upkeep.mjs
a9b35ad77520689138cb7b1977ad6e7f905ccf24 supabase/functions/_shared/99food-sandbox-token-upkeep.mjs
FILES
fetch "$BROKER_REF" 0b13aecfa227939410c6a2d71676a46c2b6faf29 infra/vps-agent/broker.py "$STAGE/broker.py"
python3 -m py_compile "$STAGE/broker.py"
exec 9>>/root/pitacco-migration/99food-active-preview.lock
flock -w 250 9
export PITACCO_99FOOD_CYCLE_LOCK=held
for u in pitacco-99food-token-renewal.timer pitacco-99food-token-renewal.service pitacco-99food-sandbox-upkeep.service; do
 s=$(systemctl show -p ActiveState --value "$u")
 [[ "$s" == inactive || "$s" == failed ]]
done
[[ ! -e "$UNIT" && ! -L "$UNIT" && ! -e "$DROP" && ! -L "$DROP" ]]
systemctl is-active --quiet pitacco-99food-sandbox-cycle.timer
[[ $(systemctl show -p WorkingDirectory --value pitacco-99food-sandbox-cycle.service) == "$BASE" ]]
check(){
 node "$BASE/scripts/99food-sandbox-cycle.mjs" --check | python3 -c '
import json,sys
p=json.loads(sys.stdin.read().split("99FOOD_CYCLE ",1)[1])
assert p["status"]=="check" and p["isolated"] is True and p["legacySafe"] is True
assert p["reservations"]==0 and p["review"]==0
'
}
check
[[ $(db -qAt <<'SQL'
select not exists(select 1 from pitacco_private.food99_action_journal where store_id='1481c0c6-5b87-4737-9d1a-96ae5c1615d9' and state in ('reserved','api_acknowledged'))
and not exists(select 1 from pitacco_private.food99_preparation_requests where store_id='1481c0c6-5b87-4737-9d1a-96ae5c1615d9' and state='claimed')
and to_regprocedure('pitacco_private.food99_close_old_overlap(uuid,integer,timestamptz,bigint)') is null
and to_regprocedure('pitacco_private.food99_reserve_delivery_code_bound(uuid,uuid,uuid,text,uuid,uuid,integer,text,text,text,integer,text,bigint)') is not null;
SQL
) == t ]]
while read -r hash f; do
 [[ -f "$BASE/$f" && ! -L "$BASE/$f" && $(git hash-object "$BASE/$f") == "$hash" ]]
 mkdir -p "$BACKUP/$(dirname "$f")"
 cp -a "$BASE/$f" "$BACKUP/$f"
done <<'OLD'
11a3238500e5189eb717535b7305ab706c8ad67a scripts/99food-sandbox-cycle.mjs
98260e1a43eb6836cb022dd6227b4ae1c86dceaa scripts/99food-sandbox-token-upkeep.mjs
7de6005b880a3aca7eb86b0808481f838af261f0 supabase/functions/_shared/99food-sandbox-token-upkeep.mjs
OLD
[[ -f "$BROKER" && ! -L "$BROKER" && $(git hash-object "$BROKER") == e83d9a397ade251a5c4dd3dfd852c6a82edf1de6 ]]
cp -a "$BROKER" "$BACKUP/broker"
db -qAt <<'SQL' > "$BACKUP/rollback.sql"
select 'BEGIN;';
select pg_get_functiondef('pitacco_private.food99_commit_token_upkeep(uuid,text,text,text,integer,timestamptz,text,bigint)'::regprocedure)||';';
select 'DROP FUNCTION IF EXISTS pitacco_private.food99_close_old_overlap(uuid,integer,timestamptz,bigint);';
select 'COMMIT;';
SQL
grep -q '^CREATE OR REPLACE FUNCTION' "$BACKUP/rollback.sql"
cat > "$STAGE/pitacco-99food-sandbox-upkeep.service" <<EOF
[Unit]
Description=Pitacco 99Food sandbox independent credential renewal
After=network-online.target docker.service
[Service]
Type=oneshot
User=root
UMask=0077
WorkingDirectory=$BASE
Environment=PITACCO_99FOOD_RENEWAL_LOCK=held
ExecStart=/usr/bin/flock -n /root/pitacco-migration/99food-independent-upkeep.lock $NODE $BASE/scripts/99food-sandbox-token-upkeep.mjs --parallel
TimeoutStartSec=235
StandardOutput=journal
StandardError=journal
EOF
printf '%s\n' '[Service]' 'Environment=PITACCO_99FOOD_ASYNC_RENEWAL=true' > "$STAGE/dropin"
systemd-analyze verify "$STAGE/pitacco-99food-sandbox-upkeep.service"
CHANGED=1
db < "$STAGE/docs/sql/99food-sandbox-overlap-close.sql"
for f in "${FILES[@]}"; do
 cp "$STAGE/$f" "$BASE/$f"
 node --check "$BASE/$f"
done
install -o root -g root -m 0644 "$STAGE/pitacco-99food-sandbox-upkeep.service" "$UNIT"
install -d -o root -g root -m 0755 "$(dirname "$DROP")"
install -o root -g root -m 0644 "$STAGE/dropin" "$DROP"
systemctl daemon-reload
[[ $(systemctl show -p Environment --value pitacco-99food-sandbox-cycle.service) == *PITACCO_99FOOD_ASYNC_RENEWAL=true* ]]
[[ $(systemctl show -p LoadState --value pitacco-99food-sandbox-upkeep.service) == loaded ]]
check
[[ $(db -qAt <<'SQL'
select to_regprocedure('pitacco_private.food99_close_old_overlap(uuid,integer,timestamptz,bigint)') is not null
and not has_function_privilege('authenticated','pitacco_private.food99_close_old_overlap(uuid,integer,timestamptz,bigint)','EXECUTE');
SQL
) == t ]]
install -o root -g root -m 0755 "$STAGE/broker.py" "$BROKER.new"
mv -f "$BROKER.new" "$BROKER"
SUCCESS=1
echo FOOD99_RENOVACAO_INDEPENDENTE_INSTALADA
echo NENHUM_CONTAINER_REINICIADO
