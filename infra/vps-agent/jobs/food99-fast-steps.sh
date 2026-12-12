#!/bin/bash
set -euo pipefail
umask 077
REF=ff7c67f6cacb5dd76daa43436e9b29a3eef2c0de
BROKER_REF=ca8865404ccc3a9fca9d6d5518a031aa7f543d4c
BASE=/root/pitacco-migration/99food-release-1ElURc/pacote
BROKER=/usr/local/libexec/pitacco-vps-broker
TIMER=pitacco-99food-sandbox-cycle.timer
DROP=/etc/systemd/system/$TIMER.d/90-fast-steps.conf
STAGE=$(mktemp -d /root/pitacco-migration/food99-fast-steps-XXXXXX)
BACKUP=$(mktemp -d /root/pitacco-migration/backup-food99-fast-steps-XXXXXX)
CHANGED=0
SUCCESS=0
cleanup(){
 rc=$?
 trap - EXIT
 set +e
 if [[ "$CHANGED" == 1 && "$SUCCESS" == 0 ]]; then
  failed=0
  cp -a "$BACKUP/cycle.mjs" "$BASE/scripts/99food-sandbox-cycle.mjs" || failed=1
  cp -a "$BACKUP/broker" "$BROKER" || failed=1
  rm -f "$DROP" || failed=1
  systemctl daemon-reload || failed=1
  systemctl restart "$TIMER" || failed=1
  if [[ "$failed" == 0 ]]; then echo ROLLBACK_APLICADO; else echo ROLLBACK_INCOMPLETO; rc=1; fi
 fi
 rm -rf "$STAGE"
 echo "BACKUP: $BACKUP"
 exit "$rc"
}
trap cleanup EXIT
for c in gh git node flock systemctl python3; do command -v "$c" >/dev/null; done
fetch(){
 local ref=$1 hash=$2 f=$3 dest=$4
 gh api "repos/juniorclerio37-creator/pitacco/contents/$f?ref=$ref" --jq '.content' | base64 -d > "$dest"
 [[ $(git hash-object "$dest") == "$hash" ]]
}
fetch "$REF" 065c264979c83331bf08e30aec8888c977b2bfe1 scripts/99food-sandbox-cycle.mjs "$STAGE/cycle.mjs"
fetch "$BROKER_REF" dacc648828f6bb343380606b8ae06a69b44d2a11 infra/vps-agent/broker.py "$STAGE/broker.py"
node --check "$STAGE/cycle.mjs"
python3 -m py_compile "$STAGE/broker.py"
exec 9>>/root/pitacco-migration/99food-active-preview.lock
flock -w 250 9
export PITACCO_99FOOD_CYCLE_LOCK=held
systemctl is-active --quiet "$TIMER"
[[ $(systemctl show -p WorkingDirectory --value pitacco-99food-sandbox-cycle.service) == "$BASE" ]]
[[ $(systemctl show -p Environment --value pitacco-99food-sandbox-cycle.service) == *PITACCO_99FOOD_ASYNC_RENEWAL=true* ]]
[[ $(systemctl show -p LoadState --value pitacco-99food-sandbox-upkeep.service) == loaded ]]
for u in pitacco-99food-token-renewal.timer pitacco-99food-token-renewal.service; do
 s=$(systemctl show -p ActiveState --value "$u")
 [[ "$s" == inactive || "$s" == failed ]]
done
[[ ! -e "$DROP" && ! -L "$DROP" ]]
[[ -f "$BASE/scripts/99food-sandbox-cycle.mjs" && ! -L "$BASE/scripts/99food-sandbox-cycle.mjs" ]]
[[ $(git hash-object "$BASE/scripts/99food-sandbox-cycle.mjs") == a5e183274b6d2248dd0ddda5d22783045d028a65 ]]
[[ -f "$BROKER" && ! -L "$BROKER" && $(git hash-object "$BROKER") == 0b13aecfa227939410c6a2d71676a46c2b6faf29 ]]
check(){
 node "$BASE/scripts/99food-sandbox-cycle.mjs" --check | python3 -c '
import json,sys
p=json.loads(sys.stdin.read().split("99FOOD_CYCLE ",1)[1])
assert p["status"]=="check" and p["isolated"] is True and p["legacySafe"] is True
'
}
check
cp -a "$BASE/scripts/99food-sandbox-cycle.mjs" "$BACKUP/cycle.mjs"
cp -a "$BROKER" "$BACKUP/broker"
systemctl cat "$TIMER" > "$BACKUP/timer.txt"
printf '%s\n' '[Timer]' 'OnUnitInactiveSec=' 'OnUnitInactiveSec=3s' 'AccuracySec=1s' > "$STAGE/timer.conf"
CHANGED=1
cp "$STAGE/cycle.mjs" "$BASE/scripts/99food-sandbox-cycle.mjs"
install -d -o root -g root -m 0755 "$(dirname "$DROP")"
install -o root -g root -m 0644 "$STAGE/timer.conf" "$DROP"
systemctl daemon-reload
# Restart only the timer; never kill an executing worker or token renewal.
systemctl restart "$TIMER"
systemctl is-active --quiet "$TIMER"
systemctl show -p TimersMonotonic --value "$TIMER" | grep -E 'OnUnitInactiveUSec=3s([ ;}]|$)' >/dev/null
check
install -o root -g root -m 0755 "$STAGE/broker.py" "$BROKER.new"
mv -f "$BROKER.new" "$BROKER"
SUCCESS=1
echo FOOD99_ETAPAS_RAPIDAS_INSTALADAS
echo NENHUM_CONTAINER_REINICIADO
