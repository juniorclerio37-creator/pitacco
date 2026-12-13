#!/usr/bin/env bash
set +x
set -euo pipefail
umask 077
[[ $(id -u) == 0 ]]
STAGE=/root/pitacco-migration/99food-production-stage-a1309e8
BASE=/opt/pitacco-99food-production
COFRE=/etc/pitacco/99food-production
STATE=/var/lib/pitacco-99food-production
[[ $(stat -c '%u:%a' "$STAGE") == 0:700 && ! -L "$STAGE" ]]
[[ $(stat -c '%u:%a' "$COFRE") == 0:700 && ! -L "$COFRE" ]]
exec 9>/root/pitacco-migration/99food-production-stage.lock
flock -n 9
# All four gates must remain off, without touching database settings.
check_gates() {
  [[ $(docker exec supabase-db psql -X -w -qAt -U postgres -d postgres -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM pitacco_private.food99_production_pilot WHERE enabled OR actions_enabled OR print_enabled OR delivery_enabled") == 0 ]]
}
check_gates
WORK=$(mktemp -d)
trap 'rm -rf -- "$WORK"' EXIT
[[ $(git hash-object "$STAGE/database_adapter.py") == 7868dd35bf13fbb8a5b6e1ae2264cdb09394d633 ]]
gh api 'repos/juniorclerio37-creator/pitacco/contents/infra/99food-production/receiver_service.py?ref=94eb555c3da33a10efdf796510d298a5059bad8b' --jq '.content' | base64 -d > "$WORK/receiver_service.py"
[[ $(git hash-object "$WORK/receiver_service.py") == c316248d3691532751ec67fc1c1083bbbdf4b5c6 ]]
[[ ! -e "$BASE/v2" && ! -L "$BASE/v2" ]]
install -d -m 0700 "$BASE" "$BASE/v2" "$STATE" "$STATE/inbox"
for path in "$STAGE"/*.py; do
 [[ ! -L "$path" && -f "$path" ]]
 install -o root -g root -m 0600 "$path" "$BASE/v2/"
done
install -o root -g root -m 0600 "$WORK/receiver_service.py" "$BASE/v2/"
# Generate relay credential only if absent; do not expose the value.
if [[ ! -e "$COFRE/relay-key.cred" && ! -L "$COFRE/relay-key.cred" ]]; then
 python3 -c 'import secrets,sys;sys.stdout.write(secrets.token_hex(32))' | systemd-creds encrypt --with-key=host --name=pitacco-99food-production-relay-key - "$WORK/relay-key.cred"
 install -o root -g root -m 0600 "$WORK/relay-key.cred" "$COFRE/relay-key.cred"
fi
for c in app-secret inbox-key relay-key; do
 [[ -f "$COFRE/$c.cred" && ! -L "$COFRE/$c.cred" && $(stat -c '%u:%a' "$COFRE/$c.cred") == 0:600 ]]
done
cd "$BASE/v2"
PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s . -p 'test_*.py' -q
PYTHONDONTWRITEBYTECODE=1 python3 action_worker.py check
PYTHONDONTWRITEBYTECODE=1 python3 intake_worker.py check
cat > "$WORK/pitacco-99food-production-receiver.service" <<'UNIT'
[Unit]
Description=Pitacco 99Food production local receiver (ACK disabled)
After=network.target
[Service]
Type=simple
User=root
Group=root
WorkingDirectory=/opt/pitacco-99food-production/v2
Environment=PYTHONDONTWRITEBYTECODE=1
ExecStart=/usr/bin/python3 /opt/pitacco-99food-production/v2/receiver_service.py
LoadCredentialEncrypted=pitacco-99food-production-app-secret:/etc/pitacco/99food-production/app-secret.cred
LoadCredentialEncrypted=pitacco-99food-production-inbox-key:/etc/pitacco/99food-production/inbox-key.cred
LoadCredentialEncrypted=pitacco-99food-production-relay-key:/etc/pitacco/99food-production/relay-key.cred
NoNewPrivileges=yes
CapabilityBoundingSet=
PrivateTmp=yes
PrivateDevices=yes
ProtectSystem=strict
ProtectHome=yes
ProtectKernelTunables=yes
ProtectKernelModules=yes
ProtectControlGroups=yes
RestrictSUIDSGID=yes
RestrictAddressFamilies=AF_INET AF_UNIX
IPAddressDeny=any
IPAddressAllow=localhost
InaccessiblePaths=-/run/docker.sock -/run/containerd -/etc/pitacco -/var/lib/docker
ReadWritePaths=/var/lib/pitacco-99food-production/inbox
UMask=0077
Restart=no
[Install]
WantedBy=multi-user.target
UNIT
for type in intake action; do
 cat > "$WORK/pitacco-99food-production-$type.service" <<UNIT
[Unit]
Description=Pitacco 99Food production $type worker (pilot gated)
After=docker.service
[Service]
Type=oneshot
User=root
WorkingDirectory=/opt/pitacco-99food-production/v2
Environment=PYTHONDONTWRITEBYTECODE=1
ExecStart=/usr/bin/python3 /opt/pitacco-99food-production/v2/${type}_worker.py once
UMask=0077
NoNewPrivileges=yes
TimeoutStartSec=90
UNIT
 cat > "$WORK/pitacco-99food-production-$type.timer" <<UNIT
[Unit]
Description=Pitacco 99Food production $type timer
[Timer]
OnActiveSec=1s
OnUnitInactiveSec=2s
AccuracySec=250ms
[Install]
WantedBy=timers.target
UNIT
done
systemd-analyze verify "$WORK"/pitacco-99food-production-*.service "$WORK"/pitacco-99food-production-*.timer
for path in "$WORK"/*.service "$WORK"/*.timer; do
 [[ ! -e "/etc/systemd/system/${path##*/}" && ! -L "/etc/systemd/system/${path##*/}" ]]
done
install -o root -g root -m 0644 "$WORK"/*.service "$WORK"/*.timer /etc/systemd/system/
systemctl daemon-reload
check_gates
# Start ONLY the disabled receiver on loopback. No timer enabled.
systemctl start pitacco-99food-production-receiver.service
# Probe with local authenticated relay header; never print it.
if ! PYTHONDONTWRITEBYTECODE=1 python3 - <<'PY'
import http.client,time
from cache_current_token import ROOT,decrypt
key=decrypt(ROOT/"relay-key.cred","pitacco-99food-production-relay-key").decode("ascii")
for i in range(20):
    c=http.client.HTTPConnection("127.0.0.1",18796,timeout=1)
    try:
        c.request("POST","/99food/production",body=b"{}",headers={"X-Pitacco-Production-Relay":key})
        r=c.getresponse()
        if r.status==503 and b'"errmsg":"disabled"' in r.read():
            print("RECEPTOR_LOCAL_VALIDADO_SEM_ACK");break
    except OSError:pass
    finally:c.close()
    time.sleep(.25)
else:raise SystemExit("RECEPTOR_LOCAL_NAO_CONFIRMADO")
PY
then
 systemctl stop pitacco-99food-production-receiver.service
 exit 1
fi
check_gates
echo SERVICOS_99FOOD_PREPARADOS_RECEPCAO_BLOQUEADA
