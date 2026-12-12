#!/bin/bash
set -euo pipefail
umask 077
# Approved, immutable, sandbox-only release; never restarts production.
REF=acb47b67dfbee4eb2e80cb686789773048d13940
BASE=/root/pitacco-migration/99food-release-1ElURc/pacote
STAGE=$(mktemp -d /root/pitacco-migration/99food-agent-pr356-XXXXXX)
BACKUP=$(mktemp -d /root/pitacco-migration/backup-agent-pr356-XXXXXX)
SUCCESS=0
CHANGED=0
FILES=(scripts/99food-sandbox-intake.mjs scripts/99food-sandbox-cycle.mjs)
cleanup(){
 rc=$?
 trap - EXIT
 if [[ "$CHANGED" == 1 && "$SUCCESS" != 1 ]]; then
  for F in "${FILES[@]}"; do
   cp -a -- "$BACKUP/$F" "$BASE/$F"
  done
  echo ROLLBACK_APLICADO
 fi
 rm -rf -- "$STAGE"
 exit "$rc"
}
trap cleanup EXIT
for cmd in gh git node flock systemctl docker; do command -v "$cmd" >/dev/null; done
[[ -d "$BASE/scripts" && ! -L "$BASE/scripts" ]]
while read -r HASH F; do
 mkdir -p "$STAGE/$(dirname "$F")"
 gh api "repos/juniorclerio37-creator/pitacco/contents/$F?ref=$REF" --jq '.content' | base64 -d > "$STAGE/$F"
 [[ $(git hash-object "$STAGE/$F") == "$HASH" ]]
 node --check "$STAGE/$F"
done <<'FILES'
7d97e8bde3fd811e432f15390002590775af5b85 scripts/99food-sandbox-intake.mjs
58fc1fcbce01f600b26a727e85fb482bcc69cb8f scripts/99food-sandbox-cycle.mjs
FILES
exec 9>>/root/pitacco-migration/99food-active-preview.lock
flock -w 250 9
for UNIT in pitacco-99food-token-renewal.timer pitacco-99food-token-renewal.service; do
 STATE=$(systemctl show -p ActiveState --value "$UNIT")
 [[ "$STATE" == inactive || "$STATE" == failed ]]
done
systemctl is-active --quiet pitacco-99food-sandbox-cycle.timer
export PITACCO_99FOOD_CYCLE_LOCK=held
check(){
 node "$BASE/scripts/99food-sandbox-cycle.mjs" --check | python3 -c '
import json,sys
line=sys.stdin.read().strip()
assert line.startswith("99FOOD_CYCLE ")
p=json.loads(line[len("99FOOD_CYCLE "):])
assert p["status"]=="check" and p["isolated"] is True and p["legacySafe"] is True
assert p["review"]==0
'
}
check
# Guard against overwriting a newer deployment.
[[ $(git hash-object "$BASE/scripts/99food-sandbox-intake.mjs") == 8ac6f0e26e945ad1d7935c8fa8c4b1234eb71d88 ]]
[[ $(git hash-object "$BASE/scripts/99food-sandbox-cycle.mjs") == 29bf3f2d4aae64d7484a4a0caed1b1e2b999ce70 ]]
for F in "${FILES[@]}"; do
 [[ -f "$BASE/$F" && ! -L "$BASE/$F" ]]
 mkdir -p "$BACKUP/$(dirname "$F")"
 cp -a -- "$BASE/$F" "$BACKUP/$F"
done
CHANGED=1
for F in "${FILES[@]}"; do
 cp -- "$STAGE/$F" "$BASE/$F"
 node --check "$BASE/$F"
done
check
SUCCESS=1
echo PRIORIDADE_99FOOD_INSTALADA
echo "BACKUP: $BACKUP"
