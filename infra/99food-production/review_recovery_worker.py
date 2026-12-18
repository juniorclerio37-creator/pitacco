"""Independent bounded recovery of signed orderNew events in review.
Never sends a provider POST. No raw event, customer fields or credential logs.
"""
import fcntl
import hashlib
import os
import time
import re
from pathlib import Path
from inbox import Inbox
from event_codec import host_codec
from database_adapter import Database
from provider_reader import ProductionReader
from token_reader import read_token
from admission_worker import process_new_order
from project_order import request_id
from verify_event import exact_id

def reserve(inbox, now):
    db=inbox._connect()
    try:
        db.row_factory=__import__("sqlite3").Row
        db.execute("BEGIN IMMEDIATE")
        db.execute("CREATE TABLE IF NOT EXISTS production_review_retry(body_sha256 TEXT PRIMARY KEY REFERENCES production_inbox(body_sha256) ON DELETE CASCADE,retry_at INTEGER NOT NULL)")
        db.execute("DELETE FROM production_review_retry WHERE body_sha256 NOT IN (SELECT body_sha256 FROM production_inbox WHERE state='review' AND event_type='orderNew')")
        row=db.execute("""SELECT i.* FROM production_inbox i LEFT JOIN production_review_retry r ON r.body_sha256=i.body_sha256
         WHERE i.state='review' AND i.event_type='orderNew' AND i.provider_timestamp BETWEEN ? AND ?
         AND coalesce(r.retry_at,0)<=? ORDER BY coalesce(r.retry_at,0),i.received_at,i.body_sha256 LIMIT 1""",(now-86400,now+30,now)).fetchone()
        if row is None:
            db.commit();return None
        row=dict(row)
        db.execute("INSERT INTO production_review_retry VALUES(?,?) ON CONFLICT(body_sha256) DO UPDATE SET retry_at=excluded.retry_at",(row["body_sha256"],now+60))
        db.commit()
        if inbox.codec is not None:
            row["payload"]=inbox.codec.open(row["payload"],row["body_sha256"])
        return row
    finally:db.close()

def finish(inbox,digest):
    if not re.fullmatch(r"[a-f0-9]{64}",digest):raise ValueError("digest")
    db=inbox._connect()
    try:
        db.execute("BEGIN IMMEDIATE")
        db.execute("UPDATE production_inbox SET state='done' WHERE body_sha256=? AND state='review' AND event_type='orderNew'",(digest,))
        db.execute("DELETE FROM production_review_retry WHERE body_sha256=?",(digest,))
        db.commit()
    finally:db.close()

def cycle(inbox,db,reader,*,clock=time.time):
    if not db.admission_enabled() or not db.admission_privacy_ready():return "disabled"
    row=reserve(inbox,int(clock()))
    if row is None:return "idle"
    if hashlib.sha256(row["payload"]).hexdigest()!=row["body_sha256"]:return "integrity_review"
    oid=exact_id(row["order_id"])
    if db.admitted(oid,request_id(oid)):
        finish(inbox,row["body_sha256"]);return "duplicate"
    try:
        result=process_new_order(row,reader,db.admit,enabled=True,now=clock,recover_accepted=True)
    except (RuntimeError,ValueError):
        return "review"
    if result["status"] in ("admitted","duplicate"):
        finish(inbox,row["body_sha256"])
    return result["status"]

def main():
    if os.geteuid()!=0:raise ValueError("root_required")
    os.umask(0o077)
    with open("/run/lock/pitacco-99food-review-recovery.lock","a") as lock:
        try:fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        except BlockingIOError:return
        inbox=Inbox(Path("/var/lib/pitacco-99food-production/inbox"),codec=host_codec())
        print("99FOOD_REVIEW_RECOVERY",cycle(inbox,Database(),ProductionReader(read_token)),flush=True)

if __name__=="__main__":
    try:main()
    except Exception:raise SystemExit("99FOOD_REVIEW_RECOVERY_RETRY") from None
