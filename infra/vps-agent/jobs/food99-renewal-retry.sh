#!/bin/bash
set -euo pipefail
umask 077
BASE=/root/pitacco-migration/99food-release-1ElURc/pacote
FILE=supabase/functions/_shared/99food-sandbox-token-upkeep.mjs
REF=88222f52013048562e280619b85a0db32608fd78
OLD=a9b35ad77520689138cb7b1977ad6e7f905ccf24
NEW=9a55b939bae8b0051a3a7e4b800f3f69af09bc22
TARGET="$BASE/$FILE"
for c in gh git node systemctl; do command -v "$c" >/dev/null; done
[[ $(systemctl show -p WorkingDirectory --value pitacco-99food-sandbox-upkeep.service) == "$BASE" ]]
systemctl is-active --quiet pitacco-99food-sandbox-cycle.timer
[[ $(systemctl show -p Environment --value pitacco-99food-sandbox-cycle.service) == *PITACCO_99FOOD_ASYNC_RENEWAL=true* ]]
for u in pitacco-99food-token-renewal.timer pitacco-99food-token-renewal.service; do
 s=$(systemctl show -p ActiveState --value "$u")
 [[ "$s" == inactive || "$s" == failed ]]
done
[[ -f "$TARGET" && ! -L "$TARGET" && $(git hash-object "$TARGET") == "$OLD" ]]
TEMP=$(mktemp "$TARGET.XXXXXX")
BACKUP=$(mktemp -d /root/pitacco-migration/backup-renovacao-XXXXXX)
CHANGED=0
SUCCESS=0
cleanup(){
 rc=$?
 trap - EXIT
 set +e
 if [[ "$CHANGED" == 1 && "$SUCCESS" == 0 ]]; then
  cp -a "$BACKUP/module.mjs" "$TEMP" && mv -f "$TEMP" "$TARGET" || rc=1
 fi
 rm -f "$TEMP"
 echo "BACKUP: $BACKUP"
 exit "$rc"
}
trap cleanup EXIT
gh api "repos/juniorclerio37-creator/pitacco/contents/$FILE?ref=$REF" --jq '.content' | base64 -d > "$TEMP"
[[ $(git hash-object "$TEMP") == "$NEW" ]]
node --input-type=module --check < "$TEMP"
cp -a "$TARGET" "$BACKUP/module.mjs"
chmod --reference="$TARGET" "$TEMP"
chown --reference="$TARGET" "$TEMP"
[[ $(git hash-object "$TARGET") == "$OLD" ]]
CHANGED=1
mv -f "$TEMP" "$TARGET"
[[ $(git hash-object "$TARGET") == "$NEW" ]]
node --check "$TARGET"
SUCCESS=1
echo RENOVACAO_OTIMIZADA_INSTALADA
echo NENHUM_CONTAINER_REINICIADO
