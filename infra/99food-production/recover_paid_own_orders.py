"""Operator recovery of explicitly identified orders. Uses authenticated original
event, two fresh official reads and normal private transactional admission.
No POST to provider, no timestamp substitution, no PII in output.
"""
import argparse
import fcntl
import hashlib
import re
import sqlite3
from pathlib import Path
from inbox import Inbox
from event_codec import host_codec
from database_adapter import Database
from provider_reader import ProductionReader
from token_renewal_host import mutation_token
from verify_event import decode_event,exact_id
from project_order import project,request_id
from admission_worker import process_new_order

def main():
    parser=argparse.ArgumentParser()
    parser.add_argument("numbers",nargs="+")
    a=parser.parse_args()
    if len(a.numbers)>10 or any(not re.fullmatch(r"[1-9][0-9]{0,11}",x) for x in a.numbers):raise ValueError("invalid_targets")
    targets=set(a.numbers)
    path=Path("/var/lib/pitacco-99food-production/inbox")
    with open("/run/lock/pitacco-99food-production-intake.lock","a") as lock:
        fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        db=Database()
        if not db.admission_enabled() or not db.admission_privacy_ready():raise RuntimeError("admission_not_ready")
        inbox=Inbox(path,codec=host_codec())
        with sqlite3.connect((path/"production-inbox-encrypted.sqlite3").as_uri()+"?mode=ro",uri=True) as conn:
            ids=conn.execute("SELECT order_id,max(received_at) FROM production_inbox WHERE event_type='orderNew' GROUP BY order_id ORDER BY max(received_at) DESC LIMIT 1000").fetchall()
        matches={}
        for oid,_ in ids:
            row=inbox.original_native_event(oid,"orderNew")
            event=decode_event(row["payload"])
            d=event["data"];info=d.get("order_info") or {}
            number=str(d.get("order_index") or info.get("order_index") or "")
            if number not in targets:continue
            if number in matches:raise ValueError("ambiguous_order_number")
            if hashlib.sha256(row["payload"]).hexdigest()!=row["body_sha256"]:raise ValueError("event_integrity")
            matches[number]=row
        with mutation_token() as token:
            reader=ProductionReader(lambda:token)
            for number in sorted(targets):
                row=matches.get(number)
                if row is None:
                    print(number,"EVENTO_NAO_LOCALIZADO",flush=True);continue
                oid=exact_id(row["order_id"])
                try:
                    if db.admitted(oid,request_id(oid)):
                        print(number,"JA_IMPORTADO",flush=True);continue
                    # Refuse any order not currently accepted in the verified mode.
                    p=project(reader.detail(oid),oid)
                    print(number,"STATUS_OFICIAL",p["provider_status"],flush=True)
                    if str(p["order_index"])!=number or p["mode"]!="own" or p["provider_status"]!=200 or p["payment_method"]!=1:
                        print(number,"FORA_DO_ESCOPO",flush=True);continue
                    def admit(store,request,digest,ts,receipt):
                        if receipt.get("provider_status")!=200 or receipt.get("external_order_number")!=number or receipt.get("provider_paid_own_verified") is not True:
                            raise ValueError("recovery_scope")
                        return db.admit(store,request,digest,ts,receipt)
                    result=process_new_order(row,reader,admit,enabled=True,recover_accepted=True)
                    print(number,"RECUPERACAO",result["status"],result.get("reason",""),flush=True)
                    if result["status"] in ("admitted","duplicate") and row["state"]=="pending":
                        inbox.finish_order(row["body_sha256"],"done")
                except Exception as exc:
                    print(number,"IMPEDIMENTO",type(exc).__name__,flush=True)

if __name__=="__main__":main()
