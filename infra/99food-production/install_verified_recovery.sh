#!/usr/bin/env bash
# Deploy only the reviewed, backwards-compatible recovery lane.
# No edits to the live intake worker, SQL schema, pilot switches or existing units.
set -euo pipefail
umask 077
APP=/opt/pitacco-99food-production/v4
UNIT=pitacco-99food-production-review-recovery
test "$(id -u)" = 0
test -d "$APP"
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
PY=$(command -v python3)
# Prefer the actual intake interpreter when ExecStart directly invokes Python.
E=$(systemctl show -p ExecStart --value pitacco-99food-production-intake.service)
if [[ "$E" =~ path=([^[:space:]\;]+/python[0-9.]*)[[:space:]\;] ]]; then
  PY="${BASH_REMATCH[1]}"
fi
[[ "$PY" =~ ^/[a-zA-Z0-9_./-]+$ ]] && test -x "$PY"
gh api 'repos/juniorclerio37-creator/pitacco/contents/infra/99food-production/review_recovery_host.py?ref=cab5f49101f051ba0686ac7ca659687671db7203' --jq '.content' | base64 -d > "$T/review_recovery_host.py"
test "$(git hash-object "$T/review_recovery_host.py")" = 78675f82c38bc1fcaf5a0b65343a661346802d3b
cd "$APP"
CHECK=$(PYTHONPATH="$APP" "$PY" -B "$T/review_recovery_host.py" check)
printf '%s\n' "$CHECK"
grep -q '^REVIEW_RECOVERY_CHECK_OK recent_review=' <<< "$CHECK"
PYTHONPATH="$APP" "$PY" -B - <<'PYTHON'
import collections,json,sqlite3,time
from pathlib import Path
from database_adapter import Database
from project_order import request_id
from verify_event import exact_id
p=Path('/var/lib/pitacco-99food-production/inbox/production-inbox-encrypted.sqlite3')
with sqlite3.connect(p.as_uri()+'?mode=ro',uri=True,timeout=2) as c:
    ids=c.execute("SELECT DISTINCT order_id FROM production_inbox WHERE event_type='orderNew' AND state='review' AND provider_timestamp>=? AND order_id IS NOT NULL LIMIT 100",(int(time.time())-86400,)).fetchall()
counts=collections.Counter()
db=Database()
for (oid,) in ids:
    try:
        oid=exact_id(oid)
        counts['already_admitted' if db.admitted(oid,request_id(oid)) is True else 'not_admitted']+=1
    except Exception:
        counts['unconfirmed']+=1
print('REVIEW_DISTINCT',json.dumps(dict(counts),sort_keys=True))
PYTHON
cat > "$T/$UNIT.service" <<EOF
[Unit]
Description=Pitacco 99Food bounded verified order recovery
After=network-online.target docker.service
Wants=network-online.target

[Service]
Type=oneshot
User=root
WorkingDirectory=$APP
ExecStart=$PY -B $APP/review_recovery_host.py once
UMask=0077
Nice=5
TimeoutStartSec=90
EOF
cat > "$T/$UNIT.timer" <<EOF
[Unit]
Description=Pitacco 99Food automatic recovery of verified orders

[Timer]
OnBootSec=45s
OnUnitInactiveSec=30s
AccuracySec=5s
Unit=$UNIT.service

[Install]
WantedBy=timers.target
EOF
# Refuse to replace any differing installed files; reruns are idempotent.
for f in "$APP/review_recovery_host.py" "/etc/systemd/system/$UNIT.service" "/etc/systemd/system/$UNIT.timer"; do
  if test -e "$f" || test -L "$f"; then
    test ! -L "$f"
    cmp -s "$f" "$T/$(basename "$f")" || { echo "EXISTING_DIFFERENT_FILE: $(basename "$f")"; exit 1; }
  fi
done
for kind in service timer; do
  state=$(systemctl show -p LoadState --value "$UNIT.$kind")
  if test "$state" != not-found && ! test -f "/etc/systemd/system/$UNIT.$kind"; then
    echo "EXISTING_UNIT: $UNIT.$kind"; exit 1
  fi
done
install -m 0700 "$T/review_recovery_host.py" "$APP/review_recovery_host.py"
install -m 0644 "$T/$UNIT.service" "/etc/systemd/system/$UNIT.service"
install -m 0644 "$T/$UNIT.timer" "/etc/systemd/system/$UNIT.timer"
systemctl daemon-reload
systemctl enable --now "$UNIT.timer"
systemctl is-active "$UNIT.timer"
echo 'RECUPERACAO_AUTOMATICA_INSTALADA'
