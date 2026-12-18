"""Passive 99Food timer inspector. Never reads credentials, journal bodies or order payloads."""
import json
import os
import subprocess

COMPONENTS = {
    "intake": "pitacco-99food-production-intake",
    "actions": "pitacco-99food-production-action",
    "logistics": "pitacco-99food-production-logistics",
    "finance": "pitacco-99food-production-unified-finance",
    "renewal": "pitacco-99food-production-renewal",
    "review_recovery": "pitacco-99food-production-review-recovery",
    "completion": "pitacco-99food-official-completion",
    "scheduler": "pitacco-99food-multishop-scheduler",
    "manifest": "pitacco-99food-multishop-manifest-sync",
    "invitations": "pitacco-99food-invite",
    "enrollment": "pitacco-99food-auto-enrollment",
    "activation": "pitacco-99food-multishop-auto-activation",
    "stage_sync": "pitacco-99food-stage-sync"
}
PROPERTIES = ("LoadState","ActiveState","SubState","Result","ExecMainExitTimestamp")
def show(unit, run=subprocess.run):
    try:
        result = run(["systemctl","show","--no-pager",*[f"--property={p}" for p in PROPERTIES],unit],
                     text=True,capture_output=True,check=True,timeout=2)
        values = dict(line.split("=",1) for line in result.stdout.splitlines() if "=" in line)
        return {k:values[k] for k in PROPERTIES if k in values}
    except (OSError,subprocess.SubprocessError,ValueError):
        return {}
def classify(timer, service):
    if not timer or not service: return "unknown"
    if timer.get("LoadState") != "loaded" or service.get("LoadState") != "loaded": return "missing"
    if timer.get("ActiveState") == "failed" or service.get("ActiveState") == "failed": return "failed"
    if timer.get("ActiveState") != "active": return "inactive"
    if service.get("ActiveState") in ("active","activating","deactivating"): return "running"
    result=service.get("Result")
    if result and result != "success": return "failed"
    # A newly loaded but never executed oneshot is not proven healthy.
    if timer.get("SubState") not in ("waiting","running","elapsed") or result != "success":
        return "not_confirmed"
    if timer.get("SubState") == "elapsed": return "not_confirmed"
    if not service.get("ExecMainExitTimestamp") or service["ExecMainExitTimestamp"]=="n/a": return "not_confirmed"
    return "scheduled"
def collect(run=subprocess.run):
    return {name:classify(show(unit+".timer",run),show(unit+".service",run)) for name,unit in COMPONENTS.items()}
def publish(snapshot,run=subprocess.run):
    if set(snapshot)!=set(COMPONENTS) or any(v not in ("scheduled","running","failed","inactive","not_confirmed","missing","unknown") for v in snapshot.values()):
        raise ValueError("invalid_snapshot")
    # Snapshot contains only fixed component names and enumerated states. No identifiers or secrets.
    result=run(["docker","exec","-i","-e","PGOPTIONS=-c statement_timeout=8000 -c lock_timeout=2000",
        "supabase-db","psql","-X","-w","-qAt","-U","postgres","-d","postgres","-v","ON_ERROR_STOP=1",
        "-v","snapshot="+json.dumps(snapshot,separators=(",",":"))],
        input="SELECT pitacco_private.record_marketplace_runtime_health_v2(:'snapshot'::jsonb);\n",
        text=True,capture_output=True,check=True,timeout=12)
    if result.stdout.strip()!="t":raise RuntimeError("snapshot_not_confirmed")
def main():
    if os.geteuid()!=0:raise ValueError("root_required")
    os.umask(0o077)
    snapshot=collect()
    publish(snapshot)
    print("PITACCO_MARKETPLACE_HEALTH_SNAPSHOT_OK",flush=True)
if __name__=="__main__":
    try:main()
    except Exception:raise SystemExit("PITACCO_MARKETPLACE_HEALTH_SNAPSHOT_UNCONFIRMED") from None
