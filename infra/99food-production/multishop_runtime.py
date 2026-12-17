"""Account-bound host entry points. No implicit enrollment or activation.

The PostgreSQL registry is authoritative. The operator must also enroll the
connection in a root-owned manifest and provision unique encrypted files.
A failed/disabled account never selects another account's token.
"""
import argparse
import contextlib
import fcntl
import json
import os
import uuid
from pathlib import Path
from cache_current_token import ROOT,check_private,decrypt,APP_NAME
from database_adapter import Database,ScopedOperationsDatabase
from event_codec import EventCodec
from inbox import Inbox
from shop_scope import ShopScope,LEGACY_SCOPE
from verify_event import ProductionShopRegistry,unique_object,invalid_constant
from token_reader import credential_location
from token_renewal_host import HostRenewal,mutation_token
from token_renewal import renew
from provider_reader import ProductionReader
from provider_writer import ProductionWriter
from intake_worker import run_round
from action_worker import cycle as action_cycle
from logistics_worker import cycle as logistics_cycle
from scoped_finance_worker import cycle as finance_cycle
from scoped_own_recovery import cycle as own_recovery_cycle
from scoped_preparation_recovery import cycle as preparation_recovery_cycle
from scoped_external_stage import cycle as external_stage_cycle
from scoped_external_completion import cycle as external_completion_cycle

MANIFEST=ROOT/"multishop-runtime.json"
INBOX=Path("/var/lib/pitacco-99food-production/inbox")
LANES=frozenset(("intake","actions","logistics","renewal","payment","reconciliation","completion"))
FLAGS=("actions","logistics")

def validate_records(records):
    if not isinstance(records,list) or len(records)>3000:raise ValueError("registry_format")
    ProductionShopRegistry(records)
    result={}
    for r in records:
        scope=ShopScope(r["store_id"],r["app_id"],r["app_shop_id"],r["shop_id"],r["connection_id"])
        if scope.provider_identity[:2]==LEGACY_SCOPE.provider_identity[:2]:
            # The primary legacy queue cannot be moved while it has outstanding
            # obligations. A separate, audited cutover is required.
            raise ValueError("legacy_scope_cutover_required")
        if type(r.get("cutover")) is not int or r["cutover"]<=0 or any(type(r.get(k)) is not bool for k in FLAGS):
            raise ValueError("registry_flags")
        result[scope.connection_id]=(scope,r)
    return result

def load_manifest(path=MANIFEST):
    check_private(ROOT,0o700,True)
    check_private(path,0o600)
    raw=path.read_bytes()
    if len(raw)>1048576:raise ValueError("manifest_size")
    data=json.loads(raw,object_pairs_hook=unique_object,parse_constant=invalid_constant)
    if not isinstance(data,dict) or set(data)!={"version","enabled","accounts"} or data["version"]!=1 or type(data["enabled"]) is not bool:
        raise ValueError("manifest_format")
    if not isinstance(data["accounts"],list):raise ValueError("manifest_accounts")
    validate_records(data["accounts"])
    return data

def verified_accounts(manifest,db):
    if manifest.get("enabled") is not True:return {}
    configured=validate_records(manifest["accounts"])
    live=validate_records(db.query("SELECT pitacco_private.marketplace_99food_runtime_registry_v2()"))
    # Compare identity, cutover and lane flags. A revoked or changed binding
    # is blocked, not silently replaced by another account.
    return {key:value for key,value in configured.items() if key in live and live[key]==value}

def private_root(scope):
    root,_=credential_location(scope)
    check_private(ROOT,0o700,True)
    check_private(ROOT/"accounts",0o700,True)
    check_private(root,0o700,True)
    return root

def scoped_codec(scope):
    return EventCodec(decrypt(private_root(scope)/"inbox-key.cred","pitacco-99food-production-inbox-key-"+scope.connection_id))

def scoped_secret(scope):
    value=decrypt(private_root(scope)/"app-secret.cred",APP_NAME+"-"+scope.connection_id)
    if not 16<=len(value)<=512:raise ValueError("invalid_secret")
    return value

@contextlib.contextmanager
def lane_lock(scope,lane):
    if lane not in LANES:raise ValueError("invalid_lane")
    path=private_root(scope)/(".worker-"+lane+".lock")
    fd=os.open(path,os.O_CREAT|os.O_RDWR|os.O_NOFOLLOW,0o600)
    with os.fdopen(fd,"r+") as lock:
        check_private(path,0o600)
        try:fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        except BlockingIOError:
            yield False
            return
        yield True

def run_account(scope,record,lane,*,db_factory=ScopedOperationsDatabase,lock=lane_lock,token=mutation_token,
                inbox_factory=None,renewal_factory=HostRenewal):
    if lane not in LANES:raise ValueError("invalid_lane")
    db=db_factory(scope)
    if db.admission_enabled() is not True:return {"status":"disabled"}
    if lane in FLAGS and record.get(lane) is not True:return {"status":"disabled"}
    with lock(scope,lane) as acquired:
        if not acquired:return {"status":"busy"}
        if lane=="renewal":
            return renew(renewal_factory(scope=scope),enabled=True,scope=scope)
        with token(scope=scope) as auth_token:
            reader=ProductionReader(lambda:auth_token,scope=scope)
            if lane=="intake":
                inbox=inbox_factory(scope) if inbox_factory else Inbox(INBOX,codec=scoped_codec(scope),scope=scope)
                return run_round(inbox,db,reader,enabled=True,scope=scope)
            if lane=="completion":
                inbox=inbox_factory(scope) if inbox_factory else Inbox(INBOX,codec=scoped_codec(scope),scope=scope)
                return external_completion_cycle(inbox,db,reader,scope=scope)
            if lane in ("payment","reconciliation"):
                inbox=inbox_factory(scope) if inbox_factory else Inbox(INBOX,codec=scoped_codec(scope),scope=scope)
                return finance_cycle(db,reader,lane,scope=scope,load_original=inbox.original_finance_event)
            writer=ProductionWriter(lambda:auth_token,scope=scope,own_delivery_enabled=lane=="logistics")
            if lane=="actions":
                try:
                    inbox=inbox_factory(scope) if inbox_factory else Inbox(INBOX,codec=scoped_codec(scope),scope=scope)
                    recovery=preparation_recovery_cycle(inbox,db,reader,scope=scope)["status"]
                except Exception:
                    recovery="review"
                try:
                    external=external_stage_cycle(inbox,db,reader,scope=scope)["status"]
                except Exception:
                    external="review"
                result=action_cycle(db,reader,writer,enabled=True,scope=scope)
                return dict(result,preparation_recovery=recovery,external_stage=external)
            # Recovery runs independently of regular dispatch/tracking.
            # Never give it the provider writer.
            try:
                inbox=inbox_factory(scope) if inbox_factory else Inbox(INBOX,codec=scoped_codec(scope),scope=scope)
                recovery=own_recovery_cycle(inbox,db,reader,scope=scope)["status"]
            except Exception:
                recovery="review"
            result=logistics_cycle(db,reader,writer,enabled=True,scope=scope)
            return dict(result,own_recovery=recovery)

def run_all(accounts,lane,run=run_account):
    counts={}
    for scope,record in accounts.values():
        try:status=run(scope,record,lane).get("status","review")
        except Exception:status="review"
        if status not in {"disabled","busy","review","round","checked","empty","idle","confirmed","acknowledged","invalid_code","renewed","current","cooldown","deferred","unchanged","valid","reconciled","completed","already_completed","active"}:
            status="review"
        counts[status]=counts.get(status,0)+1
    return counts

def parse_instance(value):
    lane,sep,connection=value.partition(":")
    if lane not in LANES:raise ValueError("invalid_lane")
    if sep:
        if str(uuid.UUID(connection))!=connection:raise ValueError("invalid_connection")
    return lane,connection if sep else None

def select_account(accounts,connection):
    if connection is None:return accounts
    return {connection:accounts[connection]} if connection in accounts else {}

def main():
    parser=argparse.ArgumentParser()
    parser.add_argument("lane",help="lane or lane:connection-uuid")
    parser.add_argument("mode",choices=("check","once"))
    args=parser.parse_args()
    lane,connection=parse_instance(args.lane)
    if os.geteuid()!=0:raise ValueError("root_required")
    os.umask(0o077)
    manifest=load_manifest()
    accounts=select_account(verified_accounts(manifest,Database()),connection)
    if args.mode=="check":
        print("99FOOD_MULTISHOP_CHECK accounts="+str(len(accounts)),flush=True)
        return
    if os.environ.get("PITACCO_99FOOD_MULTISHOP_WORKERS_ENABLED")!="true":
        print("99FOOD_MULTISHOP_WORKERS_DISABLED",flush=True);return
    if lane in ("payment","reconciliation") and os.environ.get("PITACCO_99FOOD_MULTISHOP_FINANCE_ENABLED")!="true":
        print("99FOOD_MULTISHOP_FINANCE_DISABLED",flush=True);return
    result=run_all(accounts,lane)
    print("99FOOD_MULTISHOP_"+lane.upper()+" "+json.dumps(result,sort_keys=True),flush=True)

if __name__=="__main__":
    try:main()
    except Exception:raise SystemExit("99FOOD_MULTISHOP_WORKER_BLOCKED") from None

