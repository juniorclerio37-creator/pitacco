#!/usr/bin/env python3
"""Real isolated SQL + encrypted vault + signed event routing. No real provider."""
import sys, subprocess, pathlib, tempfile, json, time, uuid, hashlib, os
from stage3d_credential_stage import Account
from stage3e_account_coordinator import Enrollment, RegistryRouter
from verify_event import InvalidEvent

def main():
    c=sys.argv[1]
    assert c.startswith("pitacco-multilojas-routing-") and c.rsplit("-",1)[1].isdigit()
    def inspect(template):
        return subprocess.check_output(["docker","inspect","-f",template,c],text=True).strip()
    assert inspect("{{.HostConfig.NetworkMode}}")=="none"
    assert inspect('{{index .Config.Labels "pitacco.rehearsal"}}')=="stage3e-routing"
    def query(sql):
        p=subprocess.run(["docker","exec","-i",c,"psql","-X","-h","/tmp","-U","postgres","-d","postgres","-qAt","-v","ON_ERROR_STOP=1"],input=sql+";\n",text=True,capture_output=True,check=True,timeout=20)
        return json.loads(p.stdout) if p.stdout.strip() else None
    assert query("SELECT count(*) FROM public.orders")==0
    assert query("SELECT count(*) FROM pg_constraint WHERE conname='multilojas_stage2_hold' AND convalidated")==3
    accounts=query("SELECT jsonb_agg(jsonb_build_object('store_id',store_id,'connection_id',id,'app_id','9000000000000080000','app_shop_id','synthetic-'||slot,'shop_id',external_shop_id) ORDER BY slot) FROM pitacco_private.marketplace_connections_v2")
    assert len(accounts)==3
    accounts=[Account(**a) for a in accounts]
    auth_calls=[]
    def fetch(path,params):
        if path=="/v1/auth/authtoken/get":
            a=next(a for a in accounts if a.app_shop_id==params["app_shop_id"])
            assert params["app_id"]==a.app_id and params["app_secret"]=="synthetic-secret-"+a.app_shop_id
            auth_calls.append(a.connection_id)
            return {"errno":0,"data":{"app_id":a.app_id,"app_shop_id":a.app_shop_id,"auth_token":"synthetic-token-"+a.app_shop_id,"token_expiration_time":int(time.time())+3600}}
        assert path=="/v1/shop/shop/detail"
        a=next(a for a in accounts if params["auth_token"]=="synthetic-token-"+a.app_shop_id)
        return {"errno":0,"data":{"shop_id":a.shop_id,"app_shop_id":a.app_shop_id}}
    with tempfile.TemporaryDirectory(prefix="pitacco-routing-") as t:
        root=pathlib.Path(t)/"vault";root.mkdir(mode=0o700)
        queue=pathlib.Path(t)/"queue";queue.mkdir(mode=0o700)
        e=Enrollment(query,root,fetch)
        for a in accounts:
            secret=("synthetic-secret-"+a.app_shop_id).encode()
            assert not e.prepare(a,secret,"Marca "+a.app_shop_id)["activated"]
            paths=list((root/a.connection_id).glob("*.cred"));before={p:hashlib.sha256(p.read_bytes()).hexdigest() for p in paths}
            assert not e.prepare(a,secret,"Retry")["activated"]
            assert len(paths)==3 and before=={p:hashlib.sha256(p.read_bytes()).hexdigest() for p in paths}
        assert len(auth_calls)==3
        assert query("SELECT pitacco_private.marketplace_99food_runtime_registry_v2()")==[]
        router=RegistryRouter(query,root,queue)
        def event(a,ts=None):
            raw=json.dumps({"type":"orderNew","timestamp":ts or int(time.time()),"app_id":a.app_id,"app_shop_id":a.app_shop_id,"data":{"order_id":"9000000000000030001","shop":{"shop_id":a.shop_id,"app_shop_id":a.app_shop_id}}},separators=(",",":")).encode()
            return raw,hashlib.md5(raw+("synthetic-secret-"+a.app_shop_id).encode()).hexdigest()
        def deny(raw,sig):
            try:router.record(raw,sig)
            except InvalidEvent:return
            raise AssertionError("unexpected_route")
        deny(*event(accounts[0]))
        assert not list(queue.iterdir())
        print("COFRE_SQL_VINCULO_3_CONTAS_BLOQUEADO_OK",flush=True)
        # Activation is synthetic and confined to disposable clone. No real
        # service or provider credentials involved.
        query("ALTER TABLE pitacco_private.marketplace_intake_rollout_v2 DROP CONSTRAINT multilojas_stage2_hold; ALTER TABLE pitacco_private.marketplace_99food_scope_v2 DROP CONSTRAINT multilojas_stage2_hold; ALTER TABLE pitacco_private.marketplace_99food_runtime_v2 DROP CONSTRAINT multilojas_stage2_hold; UPDATE pitacco_private.marketplace_intake_rollout_v2 SET enabled=true; UPDATE pitacco_private.marketplace_99food_scope_v2 SET enabled=true; UPDATE pitacco_private.marketplace_99food_runtime_v2 SET admission_enabled=true")
        rows=query("SELECT pitacco_private.marketplace_99food_runtime_registry_v2()");assert len(rows)==3
        for i,a in enumerate(accounts,1):
            raw,sig=event(a)
            deny(raw,"0"*32)
            assert router.record(raw,sig)["connection_id"]==a.connection_id
            assert router.record(raw,sig)["duplicate"] is True
            f=queue/("production-inbox-"+a.connection_id+".sqlite3")
            assert f.exists() and raw not in f.read_bytes()
            print("CONTA_"+str(i)+"_ROTEAMENTO_REAL_SQL_FILA_CRIPTOGRAFADA_OK",flush=True)
        assert len(list(queue.glob("*.sqlite3")))==3
        revoked=accounts[1];p=queue/("production-inbox-"+revoked.connection_id+".sqlite3")
        before=hashlib.sha256(p.read_bytes()).digest()
        query("UPDATE pitacco_private.marketplace_99food_scope_v2 SET enabled=false WHERE connection_id='"+revoked.connection_id+"'::uuid")
        deny(*event(revoked))
        assert hashlib.sha256(p.read_bytes()).digest()==before
        assert len(query("SELECT pitacco_private.marketplace_99food_runtime_registry_v2()"))==2
        assert router.record(*event(accounts[0]))["recorded"]
        assert router.record(*event(accounts[2]))["recorded"]
        print("REVOGACAO_SEM_REDIRECIONAMENTO_OU_PERDA_OK",flush=True)
    print("ENSAIO_COORDENADOR_ROTEAMENTO_OK")
if __name__=="__main__":main()
