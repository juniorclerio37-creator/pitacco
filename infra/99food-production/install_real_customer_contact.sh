#!/usr/bin/env bash
# Install only the optional real-customer-phone correction on the audited v4.
# No changes to SQL, finance, token renewal or order status; no service restart.
set -euo pipefail
umask 077
APP=/opt/pitacco-99food-production/v4
REV=8b8dd1e145a974788205525d6402200a1b0a2acf
test "$(id -u)" = 0
test -d "$APP"
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
fetch() {
  gh api "repos/juniorclerio37-creator/pitacco/contents/infra/99food-production/$1?ref=$REV" --jq '.content' | base64 -d > "$T/$1"
  test "$(git hash-object "$T/$1")" = "$2"
}
fetch customer_contact.py 4870494877dd3a001aa0f4d444d49faa449b8ebf
fetch contact_source_patch.py 61beca39c9be7868dcf709522d5ab83c33979350
fetch test_customer_contact.py 296511cf2d12f04e37701aceeaa6f022b425461f
PYTHONPATH="$T" python3 -B -m unittest discover -s "$T" -p test_customer_contact.py -q
PYTHONPATH="$T" python3 -B - "$APP" "$T" <<'PY'
import hashlib,os,stat,sys,tempfile,shutil
from pathlib import Path
from contact_source_patch import patch_source
app,stage=map(Path,sys.argv[1:])
worker=app/'admission_worker.py'
module=app/'customer_contact.py'
expected='26efca7a6f7e4d9bf30c21f5384f41ed3bbcd1fbbcb137ca04655bb5de86c921'
if worker.is_symlink() or module.is_symlink():raise SystemExit('CONTACT_SYMLINK_BLOCKED')
raw=worker.read_bytes()
helper=(stage/'customer_contact.py').read_bytes()
if module.exists() and module.read_bytes()!=helper:
    raise SystemExit('CONTACT_EXISTING_MODULE_DIFFERS')
if hashlib.sha256(raw).hexdigest()!=expected:
    raise SystemExit('CONTACT_ACTIVE_WORKER_CHANGED_NO_INSTALL')
patched=patch_source(raw.decode('utf-8')).encode('utf-8')
compile(helper,'customer_contact.py','exec')
backup=Path(tempfile.mkdtemp(prefix='contact-backup-',dir=app))
shutil.copy2(worker,backup/'admission_worker.py')
def replace(path,data,mode,uid,gid):
    fd,name=tempfile.mkstemp(prefix='.'+path.name+'.',dir=app)
    try:
        with os.fdopen(fd,'wb') as f:
            f.write(data);f.flush();os.fsync(f.fileno())
            os.fchmod(f.fileno(),mode);os.fchown(f.fileno(),uid,gid)
        os.replace(name,path)
    finally:
        if os.path.exists(name):os.unlink(name)
s=worker.stat()
if not module.exists():replace(module,helper,0o644,s.st_uid,s.st_gid)
if worker.read_bytes()!=raw:raise SystemExit('CONTACT_WORKER_CHANGED_DURING_INSTALL')
replace(worker,patched,stat.S_IMODE(s.st_mode),s.st_uid,s.st_gid)
print('CONTACT_BACKUP_CREATED')
print('CONTACT_WORKER_SHA256',hashlib.sha256(patched).hexdigest())
PY
echo 'TELEFONE_REAL_99FOOD_INSTALADO'
