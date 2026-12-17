"""Reconcile independent worker timers for exact authorized accounts.
No provider access and never starts a global worker. No in-flight service stop.
"""
import os
import subprocess
from multishop_runtime import LANES,parse_instance,load_manifest,verified_accounts
from database_adapter import Database

PREFIX="pitacco-99food-multishop@"
RENEW_PREFIX="pitacco-99food-multishop-renewal@"
SUFFIX=".timer"
LIMIT=64

def timer_name(lane,connection):
    parse_instance(lane+":"+connection)
    return (RENEW_PREFIX+connection if lane=="renewal" else PREFIX+lane+":"+connection)+SUFFIX

def managed(name):
    if not name.endswith(SUFFIX):return False
    try:
        if name.startswith(RENEW_PREFIX):
            lane,c=parse_instance("renewal:"+name[len(RENEW_PREFIX):-len(SUFFIX)])
        elif name.startswith(PREFIX):
            lane,c=parse_instance(name[len(PREFIX):-len(SUFFIX)])
            if lane=="renewal":return False
        else:return False
        return c is not None and name==timer_name(lane,c)
    except ValueError:return False

def plan(accounts,active):
    desired={timer_name(lane,c) for c,(_,r) in accounts.items()
             for lane in LANES if lane not in ("actions","logistics") or r.get(lane) is True}
    current={name for name in active if managed(name)}
    return sorted(current-desired),sorted(desired-current)

def run_systemctl(*args):
    return subprocess.run(["systemctl",*args],check=True,capture_output=True,text=True,timeout=30).stdout

def main():
    if os.geteuid()!=0 or os.environ.get("PITACCO_99FOOD_MULTISHOP_SCHEDULER_ENABLED")!="true":
        print("99FOOD_MULTISHOP_SCHEDULER_DISABLED");return
    manifest=load_manifest()
    accounts=verified_accounts(manifest,Database())
    raw=run_systemctl("list-units","--type=timer","--state=active,activating",
                     "--no-legend","--plain","--full",PREFIX+"*"+SUFFIX,RENEW_PREFIX+"*"+SUFFIX)
    active=[line.split()[0] for line in raw.splitlines() if line.split()]
    stop,start=plan(accounts,active)
    if stop:run_systemctl("stop","--no-block",*stop[:LIMIT])
    if start:run_systemctl("start","--no-block",*start[:LIMIT])
    print("99FOOD_MULTISHOP_SCHEDULER accounts=%d stop_requested=%d start_requested=%d"%
          (len(accounts),min(len(stop),LIMIT),min(len(start),LIMIT)),flush=True)
if __name__=="__main__":
    try:main()
    except Exception:raise SystemExit("99FOOD_MULTISHOP_SCHEDULER_BLOCKED") from None
