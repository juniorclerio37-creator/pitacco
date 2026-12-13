#!/usr/bin/env bash
# Interactive, local-only enrollment. No secrets in argv, environment, GitHub,
# plaintext files, shell history, or output. Does not call a provider.
set +x
set -euo pipefail
umask 077
[[ $(id -u) == 0 && -t 0 && -t 1 ]] || { echo ROOT_TTY_REQUIRED; exit 1; }
for c in systemd-creds python3 flock install stat; do command -v "$c" >/dev/null; done
DIR=/etc/pitacco/99food-production
APP_ID=5764607618813790295
NAME=pitacco-99food-production-app-secret
install -d -o root -g root -m 0700 "$DIR"
[[ ! -L "$DIR" && $(stat -c '%u:%a' "$DIR") == 0:700 ]]
exec 9>"$DIR/.enrollment.lock"
flock -n 9
[[ ! -e "$DIR/app-secret.cred" && ! -L "$DIR/app-secret.cred" ]] || { echo PRODUCTION_CREDENTIAL_ALREADY_EXISTS; exit 1; }
# Python owns the hidden input and verifies roundtrip without printing it.
python3 - "$DIR" "$APP_ID" "$NAME" <<'PY'
import getpass, os, subprocess, sys, tempfile, hmac, warnings
from pathlib import Path
directory, app_id, name = sys.argv[1:]
root = Path(directory)
warnings.simplefilter("error", getpass.GetPassWarning)
os.umask(0o077)
secret = getpass.getpass("App Secret de PRODUCAO (entrada oculta): ").encode("utf-8")
if not 16 <= len(secret) <= 512 or any(b <= 32 or b >= 127 for b in secret):
    sys.exit("FORMATO_DO_SEGREDO_INVALIDO")
again = getpass.getpass("Confirme o App Secret (entrada oculta): ").encode("utf-8")
if not hmac.compare_digest(secret, again):
    sys.exit("SEGREDOS_NAO_CONFEREM")
with tempfile.TemporaryDirectory(prefix=".enroll-", dir=root) as tmp:
    encrypted = Path(tmp) / "secret.cred"
    result = subprocess.run(["systemd-creds", "encrypt", "--with-key=host", "--name="+name, "-", str(encrypted)], input=secret, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
    if result.returncode != 0:
        sys.exit("CRIPTOGRAFIA_NAO_CONFIRMADA")
    recovered = subprocess.run(["systemd-creds", "decrypt", "--name="+name, str(encrypted), "-"], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, check=False)
    if recovered.returncode != 0 or not hmac.compare_digest(secret, recovered.stdout):
        sys.exit("VALIDACAO_CRIPTOGRAFICA_FALHOU")
    os.chmod(encrypted, 0o600)
    with encrypted.open("rb") as f: os.fsync(f.fileno())
    # No replacement/rotation during initial enrollment. Atomic publication.
    os.link(encrypted, root / "app-secret.cred")
    fd = os.open(root, os.O_RDONLY | os.O_DIRECTORY)
    try: os.fsync(fd)
    finally: os.close(fd)
print("APP_ID_PRODUCAO="+app_id)
print("COFRE_PRODUCAO_CRIPTOGRAFADO_OK")
print("WEBHOOK_E_PEDIDOS_REAIS_NAO_ATIVADOS")
PY
