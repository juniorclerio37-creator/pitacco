#!/usr/bin/env python3
"""Candidate worker -> actual scoped completion RPC in a disposable schema clone.
No production data, HTTP, provider clients, credential access or service changes.
The existing approved payment/ready fixture supplies the setup only.
"""
import copy,json,pathlib,subprocess,sys,tempfile,uuid
from contextlib import contextmanager

def main():
    if len(sys.argv)!=4:raise RuntimeError("expected container, host source and fixture")
    container=sys.argv[1]
    host=pathlib.Path(sys.argv[2]).resolve()
    fixture_path=pathlib.Path(sys.argv[3]).resolve()
    if not container.startswith("pitacco-multilojas-release-") or not container.rsplit("-",1)[-1].isdigit():
        raise RuntimeError("not_rehearsal_container")
    def run(args,**kw):
        return subprocess.run(args,text=True,capture_output=True,check=True,timeout=60,**kw).stdout
    if run(["docker","inspect","-f","{{.HostConfig.NetworkMode}}",container]).strip()!="none":
        raise RuntimeError("not_isolated")
    if run(["docker","inspect","-f",'{{index .Config.Labels "pitacco.rehearsal"}}',container]).strip()!="stage3f-release":
        raise RuntimeError("wrong_label")
    def sql(s):
        return run(["docker","exec","-i",container,"psql","-X","-h","/tmp","-U","postgres","-d","postgres","-qAt","-v","ON_ERROR_STOP=1"],input=s)
    assert sql("SELECT count(*) FROM public.orders;").strip()=="0"
    assert sql("SELECT count(*) FROM pitacco_private.marketplace_connections_v2;").strip()=="0"
    assert sql("SELECT count(*) FROM pg_constraint WHERE conname='multilojas_stage2_hold' AND convalidated;").strip()=="3"
    sys.path.insert(0,str(host))
    from database_adapter import ScopedOperationsDatabase
    from shop_scope import ShopScope
    from project_order import request_id
    from scoped_external_completion import cycle
    from test_multishop_actions import scoped_detail
    from event_codec import EventCodec
    from inbox import Inbox
    # Fixed synthetic identities match the deterministic host request UUIDs.
    store=str(uuid.uuid4())
    scopes=[ShopScope(store,"9000000000000012000","own-pay-fixture-"+str(i),
              str(9000000000000012000+i),str(uuid.uuid4())) for i in range(1,4)]
    orders=[str(9000000000000013000+i) for i in range(1,4)]
    requests=[request_id(o,scope=s) for o,s in zip(orders,scopes)]
    def arr(values):
        return "ARRAY["+",".join("'"+str(uuid.UUID(v))+"'::uuid" for v in values)+"]"
    source=fixture_path.read_text()
    split="  IF i=3 THEN\n   -- Official 600"
    assert source.count(split)==1
    source=source.split(split)[0]
    def replace(a,b):
        nonlocal source
        assert source.count(a)==1
        source=source.replace(a,b)
    replace("a uuid:=gen_random_uuid();","a uuid:='"+store+"'::uuid;")
    replace("INSERT INTO pitacco_private.marketplace_connections_v2(store_id,provider,environment,external_shop_id,slot)",
            "INSERT INTO pitacco_private.marketplace_connections_v2(id,store_id,provider,environment,external_shop_id,slot)")
    replace("VALUES(a,'99food','production',(9000000000000012000+i)::text,i)",
            "VALUES(("+arr([s.connection_id for s in scopes])+")[i],a,'99food','production',(9000000000000012000+i)::text,i)")
    replace("ext:=(9000000000000013000+i)::text; req:=gen_random_uuid();",
            "ext:=(9000000000000013000+i)::text; req:=("+arr(requests)+")[i];")
    source+="""
  -- Simulate two courier-collected orders and one unassigned order old
  -- enough for the official-completion fallback.
  IF i<>3 THEN
   UPDATE public.deliveries SET courier_id=courier,status='atribuida' WHERE id=d;
   UPDATE public.deliveries SET status='aceita' WHERE id=d;
   UPDATE public.deliveries SET status='retirada',collected_at=now()-interval '5 minutes',arrived_at=now()-interval '1 minute' WHERE id=d;
   INSERT INTO public.operation_audit(store_id,order_id,actor,action,details)
   VALUES(a,o,actor,'courier_departed_single',jsonb_build_object('delivery',d,'courier',courier));
  ELSE
   UPDATE public.deliveries SET created_at=now()-interval '3 minutes' WHERE id=d;
  END IF;
 END LOOP;
END $test$;
SET CONSTRAINTS ALL IMMEDIATE;
"""
    sql("BEGIN; SET LOCAL pitacco.multilojas_rehearsal='isolated';\n"+source+"\nCOMMIT;")
    class Transport:
        def query(self,query):
            if not query.startswith("SELECT ") or ";" in query:raise ValueError("invalid_statement")
            return json.loads(sql(query+";"))
    tr=Transport()
    class Reader:
        def __init__(self,s,oid,answer):
            self.scope=s;self.oid=oid;self.answer=answer;self.reads=0
        def detail(self,oid):
            assert oid==self.oid
            self.reads+=1
            return copy.deepcopy(self.answer)
    with tempfile.TemporaryDirectory(prefix="pitacco-completion-fixture-") as tmp:
        for i,(s,oid,rid) in enumerate(zip(scopes,orders,requests),1):
            db=ScopedOperationsDatabase(s,tr)
            assert db.admission_enabled() and db.admitted(oid,rid)
            candidates=db.external_completion_candidates()
            assert len(candidates)==1 and candidates[0]["oid"]==oid and candidates[0]["rid"]==rid,candidates
            response=scoped_detail(s,600)
            response["data"]["order_id"]=oid
            response["data"]["order_info"].update(order_id=oid,order_index=99)
            # Exercise durable identity projection, with incomplete financial
            # evidence, on the third account.
            if i==3:response["data"]["order_info"].pop("price")
            reader=Reader(s,oid,response)
            queue=Inbox(tmp,scope=s,codec=EventCodec(bytes([i])*32))
            assert cycle(queue,db,reader,scope=s)=={"status":"completed"}
            assert reader.reads==2 and db.external_completion_candidates()==[]
            assert cycle(queue,db,reader,scope=s)=={"status":"empty"}
            assert reader.reads==2
            print("CONTA_"+str(i)+"_CONCLUSAO_OFICIAL_HOST_SQL_OK",flush=True)
    result=json.loads(sql("""SELECT jsonb_build_object(
      'closed',(SELECT count(*) FROM public.deliveries WHERE status='entregue'),
      'pin_synthesized',(SELECT count(*) FROM public.deliveries WHERE delivery_code_verified_at IS NOT NULL),
      'proof',(SELECT count(*) FROM pitacco_private.food99_prod_external_completion),
      'money_invented',(SELECT count(*) FROM public.orders WHERE gross IS NOT NULL OR fees IS NOT NULL OR receipt?'courier_collection'),
      'payment_review',(SELECT count(*) FROM public.orders WHERE receipt->'provider_completion_payment_review'='true'::jsonb)
    );"""))
    assert result=={"closed":3,"pin_synthesized":0,"proof":3,"money_invented":0,"payment_review":2},result
    print("THREE_OFFICIAL_COMPLETION_WORKER_SQL_SCENARIOS_OK")
if __name__=="__main__":main()
