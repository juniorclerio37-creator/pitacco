#!/usr/bin/python3 -I
"""Privileged, local-only broker. No network, arbitrary SQL, or remote shell."""
import fcntl
import hashlib
import json
import os
import re
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path("/etc/pitacco-vps-agent")
DATA = Path("/var/lib/pitacco-vps-broker")
UNITS = ("pitacco-99food-sandbox-cycle.timer", "pitacco-99food-sandbox-cycle.service",
         "pitacco-99food-token-renewal.timer", "docker.service", "pitacco-99food-sandbox-upkeep.service")
CONTAINERS = ("supabase-db", "supabase-edge-functions", "supabase-auth",
              "supabase-rest", "supabase-realtime")
ENV = {"PATH": "/usr/sbin:/usr/bin:/sbin:/bin", "LANG": "C", "LC_ALL": "C", "HOME": "/root"}
JOB = re.compile(r"[a-z][a-z0-9-]{0,47}\Z")
SHA = re.compile(r"[0-9a-f]{64}\Z")
MARKERS = ("waiting_lease", "waiting_auth_cooldown", "renewal_cycle",
           "intake_only", "renewed", "near_expiry", "review", "cycle",
           "99FOOD_PIN_FAILURE", "99FOOD_INTAKE_BLOQUEADO", "99FOOD_WORKER_BLOQUEADO", "99FOOD_OVERLAP_CACHE_CONFIRMED")

def validate(req):
    if not isinstance(req, dict):
        raise ValueError("invalid")
    op = req.get("op")
    if op in ("health", "99food", "logs", "restart-test", "backup"):
        if set(req) != {"op"}:
            raise ValueError("invalid")
    elif op == "job":
        if set(req) != {"op", "name", "sha256"} or not isinstance(req["name"], str) or not JOB.fullmatch(req["name"]) or not isinstance(req["sha256"], str) or not SHA.fullmatch(req["sha256"]):
            raise ValueError("invalid")
    else:
        raise ValueError("invalid")
    return op

def run(args, timeout=12, input=None, stdout=subprocess.PIPE):
    return subprocess.run(args, input=input, stdout=stdout, stderr=subprocess.DEVNULL,
                          timeout=timeout, check=False, env=ENV, cwd="/", text=True)

def sql(query):
    p = run(["/usr/bin/docker", "exec", "-i", "-e",
             "PGOPTIONS=-c statement_timeout=5000 -c lock_timeout=1000",
             "supabase-db", "psql", "-X", "-w", "-qAt", "-U", "postgres", "-d", "postgres",
             "-v", "ON_ERROR_STOP=1"], input="BEGIN READ ONLY;\n"+query+"\nROLLBACK;\n")
    if p.returncode:
        raise RuntimeError("db_unavailable")
    return p.stdout.strip()

def health():
    units = {}
    for u in UNITS:
        s = run(["/usr/bin/systemctl", "is-active", u]).stdout.strip()
        units[u] = s if s in ("active", "inactive", "failed", "activating", "deactivating") else "unknown"
    containers = {}
    for c in CONTAINERS:
        p = run(["/usr/bin/docker", "inspect", "-f", "{{.State.Status}}", c])
        v = p.stdout.strip()
        containers[c] = v if v in ("running", "exited", "restarting", "created", "paused", "dead") else "unknown"
    d = shutil.disk_usage("/")
    return {"units": units, "containers": containers, "disk_free_mib": d.free//1048576,
            "courier_push": courier_push_health()}

def courier_push_health():
    # Aggregate only. Do not select device tokens, identities, raw logs or
    # scheduler commands. A missing migration is reported, not bypassed.
    try:
        raw=sql("""SELECT json_build_object(
 'enabled',coalesce((SELECT enabled FROM pitacco_private.courier_push_settings WHERE singleton),false),
 'cron_active',exists(SELECT 1 FROM cron.job WHERE jobname='pitacco-courier-push' AND active),
 'cron_vault_configured',exists(SELECT 1 FROM vault.secrets WHERE name='pitacco_push_cron_secret'),
 'registered_devices',(SELECT count(*) FROM pitacco_private.courier_push_device WHERE expires_at>now()),
 'test_device_registered',exists(SELECT 1 FROM pitacco_private.courier_push_device WHERE courier_id='d2c2d04a-8545-449f-94f3-b67f5237d6c3' AND expires_at>now()),
 'test_native_registered',exists(SELECT 1 FROM pitacco_private.courier_push_device WHERE courier_id='d2c2d04a-8545-449f-94f3-b67f5237d6c3' AND expires_at>now() AND push_protocol='data_only'),
 'pending',(SELECT count(*) FROM pitacco_private.courier_push_outbox WHERE sent_at is null AND expires_at>now()),
 'sent_recent',(SELECT count(*) FROM pitacco_private.courier_push_outbox WHERE sent_at>now()-interval '30 minutes'),
 'test_scope_installed',to_regprocedure('pitacco_private.food99_test_courier_push_allowed(uuid,uuid,uuid)') is not null);
""")
        data=json.loads(raw)
        if not isinstance(data,dict) or any(type(v) not in (bool,int) for v in data.values()):
            raise ValueError("invalid_metrics")
        return data
    except Exception:
        return {"available":False}

def food99():
    raw = sql("""SELECT json_build_object(
 'token_min_seconds',(SELECT min(expiration_raw-floor(extract(epoch from now())))::bigint FROM pitacco_99food_sandbox.token_cache),
 'auth_reservations',(SELECT count(*) FROM pitacco_99food_sandbox.token_gate WHERE reserved_until>now()),
 'queued',(SELECT count(*) FROM pitacco_private.food99_preparation_requests WHERE state='queued'),
 'review',(SELECT count(*) FROM pitacco_private.food99_preparation_requests WHERE state IN ('claimed','review')),
 'pending_journals',(SELECT count(*) FROM pitacco_private.food99_action_journal WHERE state IN ('reserved','api_acknowledged')),
 'latest_event_to_admission_seconds',(SELECT round(extract(epoch from r.processed_at)-i.event_timestamp)::bigint FROM pitacco_private.food99_intake_results r JOIN pitacco_99food_sandbox.inbox i ON i.id=r.inbox_id AND i.store_id=r.store_id WHERE r.store_id='1481c0c6-5b87-4737-9d1a-96ae5c1615d9' AND r.disposition='admitted' AND i.event_type='orderNew' ORDER BY r.processed_at DESC LIMIT 1),
 'latest_admitted_epoch',(SELECT floor(extract(epoch from max(processed_at)))::bigint FROM pitacco_private.food99_intake_results WHERE store_id='1481c0c6-5b87-4737-9d1a-96ae5c1615d9' AND disposition='admitted'),
 'latest_step_queue_seconds',(SELECT round(extract(epoch from claimed_at-created_at))::bigint FROM pitacco_private.food99_preparation_requests WHERE store_id='1481c0c6-5b87-4737-9d1a-96ae5c1615d9' AND state='confirmed' AND claimed_at IS NOT NULL AND resolved_at IS NOT NULL ORDER BY resolved_at DESC LIMIT 1),
 'latest_step_processing_seconds',(SELECT round(extract(epoch from resolved_at-claimed_at))::bigint FROM pitacco_private.food99_preparation_requests WHERE store_id='1481c0c6-5b87-4737-9d1a-96ae5c1615d9' AND state='confirmed' AND claimed_at IS NOT NULL AND resolved_at IS NOT NULL ORDER BY resolved_at DESC LIMIT 1),
 'latest_step_confirmed_epoch',(SELECT floor(extract(epoch from max(resolved_at)))::bigint FROM pitacco_private.food99_preparation_requests WHERE store_id='1481c0c6-5b87-4737-9d1a-96ae5c1615d9' AND state='confirmed'));
""")
    data = json.loads(raw)
    keys = {"token_min_seconds","auth_reservations","queued","review","pending_journals","latest_event_to_admission_seconds","latest_admitted_epoch","latest_step_queue_seconds","latest_step_processing_seconds","latest_step_confirmed_epoch"}
    if set(data) != keys or any(v is not None and type(v) is not int for v in data.values()):
        raise RuntimeError("invalid_metrics")
    return data

def logs():
    p = run(["/usr/bin/journalctl", "-u", UNITS[1], "-u", "pitacco-99food-sandbox-upkeep.service", "--since", "-15min", "-n", "500", "--no-pager", "-o", "cat"])
    if p.returncode:
        raise RuntimeError("journal_unavailable")
    # Aggregate only known markers; never publish raw log lines.
    lines=p.stdout.splitlines()
    proof={}
    for stage in ("before_refresh","refresh_accepted","before_new_token_read","new_token_observed"):
        for outcome in ("accepted","unconfirmed"):
            marker="99FOOD_OLD_TOKEN_PROBE "+stage+" "+outcome
            proof[stage+"_"+outcome]=sum(line.strip()==marker for line in lines)
    return {"counts": {m: sum(m in line for line in lines) for m in MARKERS},
            "old_token_read_probe": proof}

def backup():
    dest = DATA/"backups"
    dest.mkdir(mode=0o700, exist_ok=True)
    if any(time.time()-f.stat().st_mtime < 3600 for f in dest.glob("*.dump")):
        raise RuntimeError("backup_cooldown")
    size = int(sql("SELECT pg_database_size(current_database());"))
    if shutil.disk_usage(dest).free < size*2+1024**3:
        raise RuntimeError("insufficient_space")
    fd, tmp = tempfile.mkstemp(prefix="db-", suffix=".partial", dir=dest)
    try:
        with os.fdopen(fd, "w") as out:
            p = run(["/usr/bin/docker", "exec", "supabase-db", "pg_dump", "-w", "-U", "postgres",
                     "-d", "postgres", "-Fc"], timeout=600, stdout=out)
            out.flush()
            os.fsync(out.fileno())
        if p.returncode or Path(tmp).stat().st_size < 64:
            raise RuntimeError("backup_failed")
        target = Path(tmp).with_suffix(".dump")
        os.replace(tmp, target)
        return {"backup": target.name, "bytes": target.stat().st_size,
                "scope": "postgres_database_only", "stored_locally": True}
    finally:
        Path(tmp).unlink(missing_ok=True)

def trusted(path, directory=False):
    s = path.lstat()
    if s.st_uid != 0 or s.st_mode & 0o022 or not (stat.S_ISDIR(s.st_mode) if directory else stat.S_ISREG(s.st_mode)):
        raise RuntimeError("untrusted_local_policy")

def job(req):
    # Explicit local root approval is a file installed into this directory.
    # No download, edit, environment injection or arbitrary argv via GitHub.
    jobs = ROOT/"jobs"
    trusted(ROOT, True)
    trusted(jobs, True)
    path = jobs/(req["name"]+".sh")
    trusted(path)
    with path.open("rb") as f:
        data = f.read(1024*1024+1)
    if len(data)>1024*1024 or hashlib.sha256(data).hexdigest()!=req["sha256"]:
        raise RuntimeError("job_not_approved")
    # Each approval is single-use. Consume it before executing, even on failure.
    consumed=DATA/"consumed"
    consumed.mkdir(mode=0o700,exist_ok=True)
    marker=consumed/(req["name"]+"-"+req["sha256"])
    try:
        fd=os.open(marker,os.O_WRONLY|os.O_CREAT|os.O_EXCL,0o600)
        with os.fdopen(fd,"w") as out:
            out.write(str(time.time()))
            out.flush()
            os.fsync(out.fileno())
    except FileExistsError:
        raise RuntimeError("job_already_consumed")
    # A root-only immutable snapshot prevents changes between hash and execution.
    with tempfile.NamedTemporaryFile(dir=DATA, prefix="approved-", suffix=".sh") as f:
        f.write(data)
        f.flush()
        # Approved scripts must implement their own backup/rollback and scope.
        # Keep output local, root-only; arbitrary job output can contain secrets.
        logdir=DATA/"job-logs"
        logdir.mkdir(mode=0o700,exist_ok=True)
        log=logdir/(req["name"]+"-"+req["sha256"]+".log")
        with log.open("x") as out:
            os.chmod(log,0o600)
            p=subprocess.Popen(["/bin/bash","--noprofile","--norc",f.name],stdout=out,
                stderr=subprocess.STDOUT,env=ENV,cwd="/",start_new_session=True)
            try:
                code=p.wait(timeout=900)
            except subprocess.TimeoutExpired:
                os.killpg(p.pid,signal.SIGKILL)
                p.wait()
                raise RuntimeError("job_timeout_reconciliation_required")
    return {"job": req["name"], "exit_code": code,"success":code==0}

def dispatch(req):
    op = validate(req)
    if op == "health":
        return health()
    if op == "99food":
        return food99()
    if op == "logs":
        return logs()
    if op == "restart-test":
        # Do not stop or kill a running order-processing service.
        p = run(["/usr/bin/systemctl", "restart", UNITS[0]], timeout=30)
        return {"timer_restarted": p.returncode == 0}
    if op == "backup":
        return backup()
    return job(req)

def main():
    os.umask(0o077)
    try:
        if os.geteuid()!=0 or len(sys.argv)!=1:
            raise ValueError("invalid_invocation")
        raw = sys.stdin.buffer.read(4097)
        if len(raw)>4096:
            raise ValueError("invalid")
        req = json.loads(raw)
        validate(req)
        trusted(DATA, True)
        with (DATA/"broker.lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX|fcntl.LOCK_NB)
            result = dispatch(req)
        print(json.dumps({"ok": True, "result": result}, separators=(",",":")))
    except Exception:
        # Details of exceptions can contain paths, SQL or secrets. Never echo.
        print('{"ok":false,"error":"operation_failed_or_busy"}')
        sys.exit(1)

if __name__ == "__main__":
    main()
