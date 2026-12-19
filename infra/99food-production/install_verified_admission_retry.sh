#!/usr/bin/env bash
# Install bounded verified retry only; no schema or pilot switch changes.
set -euo pipefail
umask 077
APP=/opt/pitacco-99food-production/v4
REV=b30918f7f9609c5ddbe3b312e2785eb48783b29a
test "$(id -u)" = 0
test -d "$APP"
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
fetch() {
  gh api "repos/juniorclerio37-creator/pitacco/contents/infra/99food-production/$1?ref=$REV" --jq '.content' | base64 -d > "$T/$1"
  test "$(git hash-object "$T/$1")" = "$2"
}
fetch verified_admission_retry.py 9260d89fad477410642478d661c50e01b7df195b
fetch financial_omission.py 6adcdf62199c07b949db3ebebc7d0fdf2f12ff74
fetch operational_admission.py 92ba67615b81b0b282421de7d9ebbb53cdc7ba20
fetch direct_financial_evidence.py 9e55297467082c290ad159aa9e5945bddc67fed2
fetch test_verified_admission_retry.py ae885b6ed0ec21e6082415b8d02f2f5be2ad8846
fetch test_financial_omission.py 5bc4c798be2488ec78d6604fd5c1caaff34300fd
fetch test_project_order.py 4ff50801c770b15f9c6d81747e3de7dec5d70093
fetch test_operational_admission.py 15c76e00dc76f7826069472c89a9a271b3f6880d
# Run from staging, not from the active worker directory. Python's default
# current-directory import otherwise shadows the staged test modules.
(
  cd "$T"
  PYTHONPATH="$T:$APP" python3 -P -B -m unittest discover -s "$T" -t "$T" -p 'test_*.py' -q
)
cd "$APP"
PYTHONPATH="$T:$APP" python3 -P -B - "$APP" "$T" <<'PY'
import ast,hashlib,inspect,os,shutil,stat,sys,tempfile
from pathlib import Path
app,stage=map(Path,sys.argv[1:])
worker=app/'admission_worker.py'
names=('verified_admission_retry.py','financial_omission.py','operational_admission.py','direct_financial_evidence.py')
expected='164697704f7c83eaa202a21eb513471a44c990350ad4398ea231251d29d03f26'
if worker.is_symlink():raise SystemExit('RETRY_SYMLINK_BLOCKED')
raw=worker.read_bytes()
if hashlib.sha256(raw).hexdigest()!=expected:
    raise SystemExit('RETRY_ACTIVE_WORKER_CHANGED_NO_INSTALL')
source=raw.decode('utf-8')
tree=ast.parse(source)
functions=[n for n in tree.body if isinstance(n,ast.FunctionDef) and n.name=='process_new_order']
if len(functions)!=1 or 'attach_agreed_contact' not in ast.get_source_segment(source,functions[0]):
    raise SystemExit('RETRY_CONTACT_PATCH_NOT_FOUND')
for name in names:
    p=app/name
    data=(stage/name).read_bytes()
    compile(data,name,'exec')
    if p.is_symlink() or (p.exists() and p.read_bytes()!=data):
        raise SystemExit('RETRY_EXISTING_MODULE_DIFFERS '+name)
patched=(source.rstrip()+'''

# Preserve the audited worker and its contact correction; wrap only admission.
_process_new_order_verified_base = process_new_order

def process_new_order(row, reader, admit, *, enabled=False, now=time.time, recover_accepted=False):
    from verified_admission_retry import admission_with_verified_retry
    return admission_with_verified_retry(_process_new_order_verified_base, row, reader, admit,
        enabled=enabled, now=now, recover_accepted=recover_accepted)
''').encode('utf-8')
# Import the exact active source and candidate without accessing live orders.
ns={'__name__':'_retry_candidate_check','__file__':str(worker)}
exec(compile(patched,str(worker),'exec'),ns)
sig=inspect.signature(ns['_process_new_order_verified_base'])
if not {'enabled','now','recover_accepted'}.issubset(sig.parameters):
    raise SystemExit('RETRY_INCOMPATIBLE_SIGNATURE')
if ns['process_new_order']({},None,None,enabled=False)!={'status':'disabled'}:
    raise SystemExit('RETRY_DISABLED_CHECK_FAILED')
backup=Path(tempfile.mkdtemp(prefix='admission-retry-backup-',dir=app))
shutil.copy2(worker,backup/'admission_worker.py')
s=worker.stat()
def replace(p,data,mode):
    fd,tmp=tempfile.mkstemp(prefix='.'+p.name+'.',dir=app)
    try:
        with os.fdopen(fd,'wb') as f:
            f.write(data);f.flush();os.fsync(f.fileno())
            os.fchmod(f.fileno(),mode);os.fchown(f.fileno(),s.st_uid,s.st_gid)
        os.replace(tmp,p)
    finally:
        if os.path.exists(tmp):os.unlink(tmp)
for name in names:
    if not (app/name).exists():replace(app/name,(stage/name).read_bytes(),0o644)
if worker.read_bytes()!=raw:raise SystemExit('RETRY_WORKER_CHANGED_DURING_INSTALL')
replace(worker,patched,stat.S_IMODE(s.st_mode))
print('RETRY_BACKUP_CREATED',backup)
print('RETRY_WORKER_SHA256',hashlib.sha256(patched).hexdigest())
PY
echo 'NOVA_TENTATIVA_99FOOD_INSTALADA'
