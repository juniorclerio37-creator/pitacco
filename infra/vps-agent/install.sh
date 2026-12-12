#!/bin/bash
set -euo pipefail
umask 077
cd -- "$(dirname -- "$0")"
SOURCE=$PWD
REPO=juniorclerio37-creator/pitacco-vps-control
USER_AGENT=pitacco-vps-agent
CONFIG=/etc/pitacco-vps-agent

[[ $(id -u) == 0 ]] || { echo EXECUTE_COMO_ROOT; exit 1; }
for cmd in gh python3 systemctl sudo visudo useradd install; do
 command -v "$cmd" >/dev/null
done
for path in "$CONFIG" /etc/systemd/system/pitacco-vps-agent.service /etc/sudoers.d/pitacco-vps-agent /usr/local/libexec/pitacco-vps-agent /usr/local/libexec/pitacco-vps-broker /var/lib/pitacco-vps-agent /var/lib/pitacco-vps-broker; do
 [[ ! -e "$path" && ! -L "$path" ]] || { echo AGENTE_JA_CONFIGURADO_NAO_SOBRESCREVER; exit 1; }
done
if id "$USER_AGENT" >/dev/null 2>&1; then echo USUARIO_JA_EXISTE; exit 1; fi
python3 -m py_compile agent.py broker.py
if ! gh api "repos/$REPO" >/dev/null 2>&1; then
 gh repo create "$REPO" --private --add-readme
fi
META=$(gh api "repos/$REPO")
read -r REPO_ID OWNER_ID < <(printf '%s' "$META" | python3 -c '
import json,sys
r=json.load(sys.stdin)
assert r["private"] is True and r["visibility"]=="private"
assert r["full_name"].lower()=="juniorclerio37-creator/pitacco-vps-control"
assert r["owner"]["login"]=="juniorclerio37-creator"
assert r["has_issues"]
print(r["id"],r["owner"]["id"])
')
unset META
echo "REPOSITORIO PRIVADO: https://github.com/$REPO"
echo 'Crie um token fine-grained em https://github.com/settings/personal-access-tokens/new'
echo 'Selecione somente pitacco-vps-control; Issues: Read and write; Metadata: Read.'
echo 'Nao selecione Contents, Actions, Administration ou All repositories.'
echo 'Cole o token aqui (entrada oculta, nao envie pelo chat).'
TMP=$(mktemp -d)
CREATED=0
SUCCESS=0
cleanup() {
 rc=$?
 trap - EXIT
 if [[ "$CREATED" == 1 && "$SUCCESS" == 0 ]]; then
  set +e
  systemctl disable --now pitacco-vps-agent.service >/dev/null 2>&1
  rm -f -- /etc/systemd/system/pitacco-vps-agent.service /etc/sudoers.d/pitacco-vps-agent /usr/local/libexec/pitacco-vps-agent /usr/local/libexec/pitacco-vps-broker
  rm -rf -- "$CONFIG" /var/lib/pitacco-vps-agent /var/lib/pitacco-vps-broker
  userdel "$USER_AGENT" >/dev/null 2>&1
  systemctl daemon-reload
  echo INSTALACAO_LOCAL_REVERTIDA
 fi
 rm -rf -- "$TMP"
 exit "$rc"
}
trap cleanup EXIT
read -r -s -p 'Token GitHub: ' TOKEN </dev/tty
echo
[[ "$TOKEN" == github_pat_* ]] || { echo TOKEN_REFINADO_OBRIGATORIO; exit 1; }
printf '%s' "$TOKEN" > "$TMP/token"
unset TOKEN
python3 -I - "$SOURCE/agent.py" "$TMP/token" "$REPO" "$REPO_ID" "$OWNER_ID" > "$TMP/config.json" <<'PY'
import importlib.util,json,sys
from pathlib import Path
s=importlib.util.spec_from_file_location("agent_install",sys.argv[1])
m=importlib.util.module_from_spec(s);s.loader.exec_module(m)
t=Path(sys.argv[2]).read_text()
cfg={"repo":sys.argv[3],"repo_id":int(sys.argv[4]),"owner_id":int(sys.argv[5])}
m.private_repo(t,cfg)
i=m.api(t,"/repos/"+cfg["repo"]+"/issues",{
"title":"Pitacco VPS Agent — controle privado",
"body":"Envie comandos em comentários novos. Operações fixas: health, 99food, logs, restart-test, backup. Formato: /pitacco-vps health. Não cole segredos. Jobs exigem aprovação local por SHA256."})
cfg["issue"]=i["number"]
print(json.dumps(cfg))
PY
if ! id "$USER_AGENT" >/dev/null 2>&1; then
 useradd --system --user-group --no-create-home --shell /usr/sbin/nologin "$USER_AGENT"
else
 echo USUARIO_JA_EXISTE_INSTALACAO_INTERROMPIDA
 exit 1
fi
CREATED=1
mkdir -p /usr/local/libexec
install -d -o root -g root -m 0755 "$CONFIG"
install -d -o root -g root -m 0700 "$CONFIG/jobs" /var/lib/pitacco-vps-broker
install -d -o "$USER_AGENT" -g "$USER_AGENT" -m 0700 /var/lib/pitacco-vps-agent
install -o root -g root -m 0755 agent.py /usr/local/libexec/pitacco-vps-agent
install -o root -g root -m 0755 broker.py /usr/local/libexec/pitacco-vps-broker
install -o root -g root -m 0644 "$TMP/config.json" "$CONFIG/config.json"
install -o root -g root -m 0600 "$TMP/token" "$CONFIG/github-token"
printf '%s\n' 'pitacco-vps-agent ALL=(root) NOPASSWD: /usr/local/libexec/pitacco-vps-broker ""' > "$TMP/sudoers"
visudo -cf "$TMP/sudoers" >/dev/null
install -o root -g root -m 0440 "$TMP/sudoers" /etc/sudoers.d/pitacco-vps-agent
visudo -c >/dev/null
cat > "$TMP/service" <<'UNIT'
[Unit]
Description=Pitacco VPS Agent — private GitHub operations
After=network-online.target
Wants=network-online.target
[Service]
Type=simple
User=pitacco-vps-agent
Group=pitacco-vps-agent
UMask=0077
LoadCredential=github-token:/etc/pitacco-vps-agent/github-token
ExecStart=/usr/bin/python3 -I /usr/local/libexec/pitacco-vps-agent
Restart=always
RestartSec=15
TimeoutStopSec=30
[Install]
WantedBy=multi-user.target
UNIT
install -o root -g root -m 0644 "$TMP/service" /etc/systemd/system/pitacco-vps-agent.service
printf '{"op":"health"}' | sudo -u "$USER_AGENT" /usr/bin/sudo -n /usr/local/libexec/pitacco-vps-broker > "$TMP/smoke"
python3 -c 'import json,sys; assert json.load(open(sys.argv[1]))["ok"] is True' "$TMP/smoke"
systemctl daemon-reload
systemctl enable --now pitacco-vps-agent.service
systemctl is-active --quiet pitacco-vps-agent.service
SUCCESS=1
echo AGENTE_INSTALADO
python3 -c 'import json,sys;c=json.load(open(sys.argv[1]));print("CANAL: https://github.com/"+c["repo"]+"/issues/"+str(c["issue"]))' "$CONFIG/config.json"
echo 'Envie um novo comentario /pitacco-vps health no canal privado para testar.'
echo 'Nenhum servico do Pitacco foi reiniciado.'
