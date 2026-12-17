#!/usr/bin/env python3
"""Bridge the approved v4 intake functions to the real SQL clone.
No production execution: caller verifies disposable Docker container.
Only synthetic provider responses are used. No provider HTTP.
"""
import hashlib,json,pathlib,subprocess,sys,tempfile,uuid
import stage3c_host_intake_rehearsal as intake
from scoped_database_transport_v2 import Scope
DBHASH="fd85af2275202facd610ac3db478a76cacd79a6c569ae283335825f248e71df3"

def run(cmd,**kw):
    return subprocess.run(cmd,check=True,text=True,capture_output=True,timeout=30,**kw).stdout

CHILD=r'''
import re, subprocess
from scoped_database_transport_v2 import Scope, ScopedDatabase
from database_adapter import Database
container, connection, other_connection = sys.argv[6:]
scope=Scope(connection,store,APP_ID,SHOP_ID,APP_SHOP_ID)
def clone_run(args,**kw):
    if args[:3]!=["docker","exec","-i"] or args[3]!="-e" or args[5]!="supabase-db" or args[6]!="psql":
        raise RuntimeError("unexpected_transport")
    args=list(args);args[5]=container;args[7:7]=["-h","/tmp"]
    j=args.index("-U")+1
    if args[j]=="supabase_admin":args[j]="ml_clone_admin"
    elif args[j]!="postgres":raise RuntimeError("unexpected_role")
    return subprocess.run(args,**kw)
transport=Database(run=clone_run)
db=ScopedDatabase(scope,transport)
assert db.registry_matches() and db.admission_enabled() and db.operational_admission_enabled()
assert transport.admission_privacy_ready()
assert process_direct_order(row,Reader(data),db,process_new_order,enabled=True,now=lambda:now)["status"]=="admitted"
assert db.admitted(oid,request_id(oid))
assert process_direct_order(row,Reader(data),db,process_new_order,enabled=True,now=lambda:now)["status"]=="duplicate"
other=ScopedDatabase(Scope(other_connection,store,APP_ID,SHOP_ID,APP_SHOP_ID),transport)
assert not other.registry_matches() and not other.admitted(oid,request_id(oid))
assert db.enqueue_auto()["status"]=="queued"
q=db.next_action()
assert q["action"]=="confirm" and q["local"]["receipt"]["marketplace_connection_id"]==connection
assert db.next_action([q["id"]]) is None and other.next_action() is None
assert not other.reserve(q["id"])
assert db.reserve(q["id"]) and db.can_send(q["id"],True)
assert db.record(q["id"],"acknowledged",0) and db.commit(q["id"],200)
assert db.next_action() is None
# Second signed original, recovered from official status 200, unknown money.
oid=str(int(oid)+100)
missing=copy.deepcopy(data);missing["order_id"]=oid;missing.pop("price");missing["status"]=100
raw,sign=event(missing)
assert inbox.record(raw,sign,secret)["recorded"] is True
review=inbox.original_native_event(oid,"orderNew")
assert review is not None
review=dict(review,state="review")
missing["status"]=200
assert recover_one(review,db,Reader(missing),process_new_order,project,request_id,exact_id,now)==("admitted",True)
assert db.admitted(oid,request_id(oid))
print(json.dumps({"normal":True,"recovered":True,"privacy":True,"isolation":True}))
'''

def main():
    if len(sys.argv)!=3:raise RuntimeError("expected host path and isolated container")
    source=pathlib.Path(sys.argv[1]);container=sys.argv[2]
    if not container.startswith("pitacco-multilojas-bridge-") or not container.rsplit("-",1)[-1].isdigit():
        raise RuntimeError("not_rehearsal_container")
    if run(["docker","inspect","-f","{{.HostConfig.NetworkMode}}",container]).strip()!="none":
        raise RuntimeError("network_not_isolated")
    if run(["docker","inspect","-f","{{index .Config.Labels \"pitacco.rehearsal\"}}",container]).strip()!="stage3c-bridge":
        raise RuntimeError("clone_label_missing")
    def sql(s):
        return run(["docker","exec","-i",container,"psql","-X","-h","/tmp","-U","ml_clone_admin","-d","postgres","-qAt","-v","ON_ERROR_STOP=1"],input=s)
    accounts=json.loads(sql("SELECT pitacco_private.marketplace_99food_runtime_registry_v2();"))
    assert len(accounts)==3 and {a["slot"] for a in accounts}=={1,2,3} and all(a["store_id"]==intake.STORE for a in accounts)
    assert sql("SELECT count(*) FROM public.orders;").strip()=="0"
    files={}
    for name,digest in (intake.HASHES|{"database_adapter.py":DBHASH}).items():
        raw=(source/name).read_bytes()
        if hashlib.sha256(raw).hexdigest()!=digest:raise RuntimeError("SOURCE_CHANGED:"+name)
        files[name]=raw.decode("utf-8")
    bridge=pathlib.Path(__file__).with_name("scoped_database_transport_v2.py").read_text()
    prefix=intake.CHILD.split("class DB:",1)[0]
    prefix=prefix.replace("store, foreign_shop, foreign_secret, n = sys.argv[2:]","store, foreign_shop, foreign_secret, n = sys.argv[2:6]")
    prefix=prefix.replace("oid='9000000000000030001'","oid=str(9000000000000030000+int(n))")
    prefix=prefix.replace("if event.startswith(('socket.','subprocess.')) or event in ('os.system','os.posix_spawn','os.exec'):","if event.startswith('socket.') or event in ('os.system','os.posix_spawn','os.exec') or (event=='subprocess.Popen' and (args[0]!='docker' or args[1][0:3]!=['docker','exec','-i'] or args[1][5]!=sys.argv[6] or args[1][6]!='psql')):")
    with tempfile.TemporaryDirectory(prefix="pitacco-bridge-") as tmp:
        for i,a in enumerate(accounts,1):
            p=pathlib.Path(tmp)/str(i);p.mkdir(mode=0o700)
            for name,s in files.items():
                if name in ("verify_event.py","inbox.py"):
                    for old,new in zip(intake.OLD,(a["app_id"],a["shop_id"],a["app_shop_id"])):s=s.replace(old,new)
                if name=="verify_event.py":s+="\nPITACCO_STORE_ID="+repr(intake.STORE)+"\n"
                if name=="project_order.py":
                    s=intake.replace(s,"from verify_event import APP_ID,","from verify_event import PITACCO_STORE_ID, APP_ID,")
                    s=intake.replace(s,'"production",APP_SHOP_ID,','"production",PITACCO_STORE_ID,')
                if name in ("admission_worker.py","direct_intake.py"):
                    s=intake.replace(s,"from verify_event import ","from verify_event import PITACCO_STORE_ID, ")
                    s=intake.replace(s,"admit(APP_SHOP_ID," if name=="admission_worker.py" else "admit_operational(APP_SHOP_ID,","admit(PITACCO_STORE_ID," if name=="admission_worker.py" else "admit_operational(PITACCO_STORE_ID,")
                if name=="review_recovery_host.py":s=intake.replace(s,"    p=project(reader.detail(oid),oid)\n",intake.RECOVERY+"    p=project(reader.detail(oid),oid)\n")
                (p/name).write_text(s)
            (p/"scoped_database_transport_v2.py").write_text(bridge)
            res=subprocess.run([sys.executable,"-I","-B","-c",prefix+CHILD,str(p),intake.STORE,"foreign-synthetic-shop","foreign-synthetic-secret",str(i),container,a["connection_id"],accounts[i%3]["connection_id"]],capture_output=True,text=True,timeout=120)
            if res.returncode:raise RuntimeError("BRIDGE_CHILD_FAILED:"+res.stderr[-2500:])
            assert json.loads(res.stdout)=={"normal":True,"recovered":True,"privacy":True,"isolation":True}
            print("CONTA_"+str(i)+"_HOST_SQL_REAL_OK",flush=True)
    result=json.loads(sql("SELECT jsonb_build_object('orders',(SELECT count(*) FROM public.orders),'identities',(SELECT count(*) FROM pitacco_private.marketplace_order_identity_v2),'unknown',(SELECT count(*) FROM pitacco_private.marketplace_99food_operational_finance_v2 WHERE state='unreconciled'),'deliveries',(SELECT count(*) FROM public.deliveries),'print_jobs',(SELECT count(*) FROM public.print_jobs));"))
    assert result=={"orders":6,"identities":6,"unknown":3,"deliveries":0,"print_jobs":0},result
    print("HOST_SQL_REAL_6_PEDIDOS_3_CONTAS_OK")
if __name__=="__main__":main()
