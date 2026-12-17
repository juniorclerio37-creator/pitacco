"""Activate only a staged production binding after fresh official shop verification.

No secrets are logged or passed in command-line arguments. An already activated
binding is never automatically re-enabled after an operator pause.
"""
import argparse
import getpass
import json
import os
import subprocess
import sys
import time
from pathlib import Path
from database_adapter import Database,uid
from multishop_runtime import load_manifest,LEGACY_SCOPE
from multishop_manifest_sync import check_vault
from provider_reader import ProductionReader,fetch_json
from shop_scope import ShopScope
from token_reader import read_token
from stage3d_credential_stage import Account
from stage3e_account_coordinator import Enrollment,_literal
from cache_current_token import ROOT

CANDIDATES="SELECT pitacco_private.marketplace_99food_activation_candidates_v2()"
UNITS=("pitacco-99food-multishop-ingress.service","pitacco-99food-multishop-manifest-sync.timer",
       "pitacco-99food-multishop-scheduler.timer","pitacco-99food-production-receiver.service",
       "pitacco-99food-production-courier.service")

def scope_row(row):
    if not isinstance(row,dict) or set(row)!={"store_id","connection_id","app_id","app_shop_id","shop_id"}:
        raise ValueError("candidate_format")
    scope=ShopScope(**row)
    if scope.provider_identity[:2]==LEGACY_SCOPE.provider_identity[:2] or scope.shop_id==LEGACY_SCOPE.shop_id:
        raise ValueError("legacy_scope")
    return scope

def official_verify(scope):
    if check_vault(scope) is not True:
        raise ValueError("vault_unconfirmed")
    # Fresh official read with the scoped encrypted token; ProductionReader
    # checks both identifiers. No provider order action is available here.
    ProductionReader(lambda:read_token(scope=scope),scope=scope).store()
    return True

def activate(db,*,verify=official_verify,clock=time.time):
    if not db.admission_privacy_ready():return {"status":"privacy_blocked","activated":0}
    rows=db.query(CANDIDATES)
    if not isinstance(rows,list) or len(rows)>3000:raise ValueError("registry")
    scopes=[scope_row(r) for r in rows]
    if len({s.connection_id for s in scopes})!=len(scopes):raise ValueError("duplicate")
    result={"status":"checked","activated":0,"unavailable":0,"already_verified":0}
    # Each verified candidate has its own atomic DB write; one account failing
    # cannot authorize another or block it. Bounded to avoid long timer runs.
    offset=(int(clock())//60*5)%len(scopes) if scopes else 0
    for scope in (scopes[offset:]+scopes[:offset])[:5]:
        try:
            if verify(scope) is not True:raise ValueError("verification")
            ts=int(clock())
            args=[uid(scope.connection_id),uid(scope.store_id)]+[_literal(x) for x in scope.provider_identity]+[str(ts)]
            value=db.query("SELECT pitacco_private.marketplace_99food_activate_verified_v2("+",".join(args)+")")
            status=value.get("status") if isinstance(value,dict) else None
            if status not in ("activated","already_verified"):raise RuntimeError("write_unconfirmed")
            result[status]+=1
        except Exception:
            result["unavailable"]+=1
    return result

def healthy():
    if load_manifest().get("enabled") is not True:return False
    for unit in UNITS:
        if subprocess.run(["systemctl","is-active","--quiet",unit],timeout=5).returncode!=0:return False
    if not Path("/run/pitacco-99food-multishop/ingress.sock").is_socket():return False
    return True

def enrollment(db,connection):
    # A manager must first create a pending reservation in Pitacco. Select
    # exact ID from SQL, never infer the target from a supplied credential.
    record=db.query("SELECT coalesce((SELECT jsonb_build_object('store_id',store_id,'connection_id',id,'shop_id',external_shop_id) FROM pitacco_private.marketplace_connections_v2 WHERE id="+uid(connection)+" AND provider='99food' AND environment='production' AND state IN ('pending','authorized')),'null'::jsonb)")
    if not isinstance(record,dict):raise ValueError("reservation")
    if not sys.stdin.isatty():raise ValueError("interactive_terminal_required")
    app_id=input("App ID 99Food: ").strip()
    app_shop=input("App Shop ID 99Food: ").strip()
    name=input("Nome da marca: ").strip()
    secret=getpass.getpass("App Secret 99Food (não aparece na tela): ").encode("ascii")
    account=Account(record["store_id"],record["connection_id"],app_id,app_shop,record["shop_id"])
    Enrollment(db.query,ROOT/"accounts",fetch_json).prepare(account,secret,name)
    print("CONTA_VERIFICADA_E_COFRE_CRIPTOGRAFADO; ATIVACAO_AUTOMATICA_AGENDADA",flush=True)

def main():
    ap=argparse.ArgumentParser()
    ap.add_argument("mode", choices=("once","list","enroll"))
    ap.add_argument("connection",nargs="?")
    a=ap.parse_args()
    if os.geteuid()!=0:raise ValueError("root_required")
    os.umask(0o077)
    db=Database()
    if a.mode=="list":
        rows=db.query("SELECT coalesce(jsonb_agg(jsonb_build_object('connection_id',id,'store_id',store_id,'shop_id',external_shop_id,'slot',slot,'state',state) ORDER BY created_at),'[]'::jsonb) FROM pitacco_private.marketplace_connections_v2 WHERE provider='99food' AND environment='production' AND external_shop_id<>'5764608224175853542' AND state IN ('pending','authorized')")
        print(json.dumps(rows,ensure_ascii=False,indent=2));return
    if a.mode=="enroll":
        if not a.connection:raise ValueError("connection_required")
        enrollment(db,a.connection);return
    if a.connection:raise ValueError("invalid_arg")
    if os.environ.get("PITACCO_99FOOD_MULTISHOP_AUTO_ACTIVATION_ENABLED")!="true" or not healthy():
        print("99FOOD_AUTO_ACTIVATION_DISABLED");return
    print("99FOOD_AUTO_ACTIVATION "+json.dumps(activate(db),sort_keys=True),flush=True)
if __name__=="__main__":
    try:main()
    except Exception:raise SystemExit("99FOOD_AUTO_ACTIVATION_BLOCKED") from None
