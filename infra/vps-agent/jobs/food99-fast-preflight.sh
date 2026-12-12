#!/bin/bash
set -euo pipefail
umask 077
BASE=/root/pitacco-migration/99food-release-1ElURc/pacote
FILE=scripts/99food-sandbox-cycle.mjs
REF=eda9b4f5ce6b9f98f67f7465f9f5252dcd957d34
OLD=065c264979c83331bf08e30aec8888c977b2bfe1
NEW=5455e9abe9239d2abb3d2217dcfc1d7fb9839259
TARGET="$BASE/$FILE"
for c in gh git node systemctl flock python3; do command -v "$c" >/dev/null; done
systemctl is-active --quiet pitacco-99food-sandbox-cycle.timer
[[ $(systemctl show -p WorkingDirectory --value pitacco-99food-sandbox-cycle.service) == "$BASE" ]]
[[ $(systemctl show -p Environment --value pitacco-99food-sandbox-cycle.service) == *PITACCO_99FOOD_ASYNC_RENEWAL=true* ]]
for u in pitacco-99food-token-renewal.timer pitacco-99food-token-renewal.service; do
 s=$(systemctl show -p ActiveState --value "$u")
 [[ "$s" == inactive || "$s" == failed ]]
done
[[ -f "$TARGET" && ! -L "$TARGET" && $(git hash-object "$TARGET") == "$OLD" ]]
TMP=$(mktemp "$TARGET.XXXXXX")
BACKUP=$(mktemp -d /root/pitacco-migration/backup-preflight-XXXXXX)
CHANGED=0
SUCCESS=0
cleanup(){
 rc=$?
 trap - EXIT
 set +e
 if [[ "$CHANGED" == 1 && "$SUCCESS" == 0 ]]; then
  cp -a "$BACKUP/cycle.mjs" "$TMP" && mv -f "$TMP" "$TARGET" || rc=1
 fi
 rm -f "$TMP"
 echo "BACKUP: $BACKUP"
 exit "$rc"
}
trap cleanup EXIT
gh api "repos/juniorclerio37-creator/pitacco/contents/$FILE?ref=$REF" --jq '.content' | base64 -d > "$TMP"
[[ $(git hash-object "$TMP") == "$NEW" ]]
node --input-type=module --check < "$TMP"
exec 9>>/root/pitacco-migration/99food-active-preview.lock
flock -w 250 9
export PITACCO_99FOOD_CYCLE_LOCK=held
check(){
 node "$TARGET" --check | python3 -c 'import json,sys; p=json.loads(sys.stdin.read().split("99FOOD_CYCLE ",1)[1]); assert p["status"]=="check" and p["isolated"] is True and p["legacySafe"] is True'
}
check
[[ $(git hash-object "$TARGET") == "$OLD" ]]
cp -a "$TARGET" "$BACKUP/cycle.mjs"
chmod --reference="$TARGET" "$TMP"
chown --reference="$TARGET" "$TMP"
CHANGED=1
mv -f "$TMP" "$TARGET"
[[ $(git hash-object "$TARGET") == "$NEW" ]]
check
SUCCESS=1
echo FOOD99_PREFLIGHT_PARALELO_INSTALADO
echo NENHUM_CONTAINER_REINICIADO
