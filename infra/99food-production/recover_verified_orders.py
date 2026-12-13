"""Recover explicitly identified signed orderNew events; never send provider mutations."""
import argparse
import fcntl
import hashlib
import re
import sqlite3
import subprocess
from pathlib import Path
from inbox import Inbox
from event_codec import host_codec
from database_adapter import Database
from provider_reader import ProductionReader
from token_reader import read_token
from verify_event import decode_event,exact_id
from project_order import project,request_id
from admission_worker import process_new_order

def safe_run(*args,**kwargs):
    try:
        return subprocess.run(*args,**kwargs)
    except subprocess.CalledProcessError as e:
        # No receipt, query, credentials or personal data in the output.
        m=re.search(r'ERROR:\s+(99FOOD_[A-Z0-9_]+)\b',e.stderr or "")
        print("BANCO",m.group(1) if m else "ERRO_SQL_NAO_CLASSIFICADO",flush=True)
        raise

def main():
    parser=argparse.ArgumentParser()
    parser.add_argument("numbers",nargs="+")
    args=parser.parse_args()
    if len(args.numbers)>10 or any(not re.fullmatch(r"[1-9][0-9]{0,11}",n) for n in args.numbers):
        raise ValueError("invalid_target")
    targets=set(args.numbers)
    path=Path("/var/lib/pitacco-99food-production/inbox")
    with open("/run/lock/pitacco-99food-production-intake.lock","a") as lock:
        fcntl.flock(lock,fcntl.LOCK_EX)
        db=Database(run=safe_run)
        if not db.admission_enabled() or not db.admission_privacy_ready():
            raise RuntimeError("admission_not_ready")
        reader=ProductionReader(read_token)
        inbox=Inbox(path,codec=host_codec())
        with sqlite3.connect((path/"production-inbox-encrypted.sqlite3").as_uri()+"?mode=ro",uri=True) as conn:
            ids=conn.execute("SELECT order_id FROM production_inbox WHERE event_type='orderNew' GROUP BY order_id ORDER BY max(received_at) DESC LIMIT 1000").fetchall()
        matches={}
        for (oid,) in ids:
            row=inbox.original_native_event(oid,"orderNew")
            if not row:continue
            d=decode_event(row["payload"])["data"]
            number=str(d.get("order_index") or (d.get("order_info") or {}).get("order_index") or "")
            if number not in targets:continue
            if number in matches or hashlib.sha256(row["payload"]).hexdigest()!=row["body_sha256"]:
                raise ValueError("ambiguous_or_invalid_event")
            matches[number]=row
        for number in sorted(targets):
            row=matches.get(number)
            if not row:
                print(number,"EVENTO_NAO_LOCALIZADO",flush=True)
                continue
            oid=exact_id(row["order_id"])
            if db.admitted(oid,request_id(oid)):
                print(number,"JA_IMPORTADO",flush=True)
                continue
            p=project(reader.detail(oid),oid)
            print(number,"STATUS_OFICIAL",p["provider_status"],flush=True)
            if str(p["order_index"])!=number or p["provider_status"]!=200:
                print(number,"FORA_DO_ESCOPO",flush=True)
                continue
            def admit(store,request,digest,ts,receipt):
                if receipt.get("provider_status")!=200 or receipt.get("external_order_number")!=number:
                    raise ValueError("recovery_scope")
                return db.admit(store,request,digest,ts,receipt)
            try:
                result=process_new_order(row,reader,admit,enabled=True,recover_accepted=True)
                print(number,"RECUPERACAO",result,flush=True)
                if result["status"] in ("admitted","duplicate") and row["state"]=="pending":
                    inbox.finish_order(row["body_sha256"],"done")
            except Exception as exc:
                print(number,"IMPEDIMENTO",type(exc).__name__,flush=True)

if __name__=="__main__":
    main()
