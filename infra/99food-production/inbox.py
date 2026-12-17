"""Durable, local-only production inbox. No HTTP acknowledgement or order actions.

The caller must not expose this to live webhooks until a separately reviewed
consumer, retention policy, and operational fallback exist. Signed payloads
contain customer data: the DB and directory must be private to the service UID.
"""
import os
import sqlite3
import stat
import time
from pathlib import Path

from verify_event import verify_for_shop, exact_id as exact_native_id
from shop_scope import LEGACY_SCOPE, ShopScope

MAX_PENDING = 10000
MAX_BYTES = 256 * 1024 * 1024

SCHEMA = """
CREATE TABLE IF NOT EXISTS production_inbox (
    body_sha256 TEXT PRIMARY KEY CHECK(length(body_sha256)=64),
    app_id TEXT NOT NULL CHECK(app_id='5764607618813790295'),
    app_shop_id TEXT NOT NULL CHECK(app_shop_id='8732707e-e0e4-47af-b930-3e7d2d9042b9'),
    shop_id TEXT NOT NULL CHECK(shop_id='5764608224175853542'),
    event_type TEXT NOT NULL,
    order_id TEXT,
    provider_timestamp INTEGER NOT NULL,
    received_at INTEGER NOT NULL,
    payload BLOB NOT NULL,
    state TEXT NOT NULL DEFAULT 'pending' CHECK(state IN ('pending','review','done'))
);
CREATE INDEX IF NOT EXISTS production_inbox_state
ON production_inbox(state,received_at,body_sha256);
CREATE TABLE IF NOT EXISTS production_order_retry (
 body_sha256 TEXT PRIMARY KEY REFERENCES production_inbox(body_sha256) ON DELETE CASCADE,
 retry_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS production_partner_retry (
 body_sha256 TEXT PRIMARY KEY REFERENCES production_inbox(body_sha256) ON DELETE CASCADE,
 retry_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS production_native_recovery (
 order_id TEXT PRIMARY KEY,
 retry_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS production_cancel_retry (
 body_sha256 TEXT PRIMARY KEY REFERENCES production_inbox(body_sha256) ON DELETE CASCADE,
 retry_at INTEGER NOT NULL
);
"""


class InboxUnavailable(RuntimeError):
    pass


class Inbox:
    def __init__(self, directory, *, codec=None, scope=LEGACY_SCOPE):
        if not isinstance(scope,ShopScope):
            raise InboxUnavailable("invalid_scope")
        self.directory = Path(directory)
        self.codec = codec
        self.scope = scope
        if scope != LEGACY_SCOPE:
            if scope.connection_id is None or codec is None:
                raise InboxUnavailable("scoped_encrypted_inbox_required")
            self.path = self.directory / ("production-inbox-"+scope.connection_id+".sqlite3")
        else:
            self.path = self.directory / ("production-inbox-encrypted.sqlite3" if codec is not None else "production-inbox.sqlite3")
        self._check_directory()
        # Create the database with mode 0600 before SQLite opens it.
        flags = os.O_CREAT | os.O_EXCL | os.O_WRONLY | os.O_NOFOLLOW
        try:
            fd = os.open(self.path, flags, 0o600)
        except FileExistsError:
            pass
        else:
            os.close(fd)
        db = self._connect()
        try:
            schema=SCHEMA
            # Each database is permanently bound to one exact provider scope.
            # Quote only trusted configuration values, never webhook fields.
            for field,old,new in zip(("app_id","app_shop_id","shop_id"),LEGACY_SCOPE.provider_identity,scope.provider_identity):
                schema=schema.replace(field+"='"+old+"'",field+"='"+new.replace("'","''")+"'")
            db.executescript(schema)
            if scope != LEGACY_SCOPE:
                db.execute("BEGIN IMMEDIATE")
                db.execute("CREATE TABLE IF NOT EXISTS marketplace_inbox_binding (singleton INTEGER PRIMARY KEY CHECK(singleton=1), store_id TEXT NOT NULL,connection_id TEXT NOT NULL, app_id TEXT NOT NULL, app_shop_id TEXT NOT NULL,shop_id TEXT NOT NULL)")
                identity=(scope.store_id,scope.connection_id,*scope.provider_identity)
                db.execute("INSERT OR IGNORE INTO marketplace_inbox_binding VALUES(1,?,?,?,?,?)",identity)
                saved=db.execute("SELECT store_id,connection_id,app_id,app_shop_id,shop_id FROM marketplace_inbox_binding WHERE singleton=1").fetchone()
                if saved!=identity:
                    db.rollback()
                    raise InboxUnavailable("inbox_binding_conflict")
                db.commit()
        finally:
            db.close()

    def _check_directory(self):
        s = self.directory.lstat()
        if not stat.S_ISDIR(s.st_mode) or s.st_uid != os.geteuid() or stat.S_IMODE(s.st_mode) != 0o700:
            raise InboxUnavailable("private_directory_required")

    def _check_file(self):
        self._check_directory()
        s = self.path.lstat()
        if not stat.S_ISREG(s.st_mode) or s.st_uid != os.geteuid() or stat.S_IMODE(s.st_mode) != 0o600 or s.st_nlink != 1:
            raise InboxUnavailable("private_database_required")

    def _connect(self):
        self._check_file()
        db = sqlite3.connect(self.path, timeout=2, isolation_level=None)
        try:
            db.execute("PRAGMA busy_timeout=2000")
            db.execute("PRAGMA journal_mode=DELETE")
            db.execute("PRAGMA synchronous=FULL")
            db.execute("PRAGMA trusted_schema=OFF")
            return db
        except BaseException:
            db.close()
            raise

    def record(self, raw, signature, secret):
        # Always validate the signature and scope, including exact retries.
        m = verify_for_shop(raw,signature,secret,app_id=self.scope.app_id,
                            app_shop_id=self.scope.app_shop_id,shop_id=self.scope.shop_id)
        payload = self.codec.seal(raw,m["body_sha256"]) if self.codec is not None else raw
        db = self._connect()
        try:
            db.execute("BEGIN IMMEDIATE")
            previous = db.execute(
                "SELECT 1 FROM production_inbox WHERE body_sha256=?",
                (m["body_sha256"],),
            ).fetchone()
            if previous:
                db.commit()
                return {"recorded": True, "duplicate": True}
            count, size = db.execute(
                "SELECT count(*),coalesce(sum(length(payload)),0) FROM production_inbox"
            ).fetchone()
            # Fail closed at the configured capacity, never drop a pending order.
            if count >= MAX_PENDING or size + len(payload) > MAX_BYTES:
                raise InboxUnavailable("capacity_reached")
            db.execute(
                """INSERT INTO production_inbox
                (body_sha256,app_id,app_shop_id,shop_id,event_type,order_id,
                 provider_timestamp,received_at,payload)
                VALUES(?,?,?,?,?,?,?,?,?)""",
                (m["body_sha256"], m["app_id"], m["app_shop_id"], m["shop_id"],
                 m["event_type"], m["order_id"], m["timestamp"], int(time.time()), payload),
            )
            db.commit()
            # A successful return is only persistence evidence, NOT an API ACK.
            return {"recorded": True, "duplicate": False}
        except BaseException:
            db.rollback()
            raise
        finally:
            db.close()

    def counts(self):
        db = self._connect()
        try:
            result = {"pending": 0, "review": 0, "done": 0}
            for state, count in db.execute("SELECT state,count(*) FROM production_inbox GROUP BY state"):
                result[state] = count
            return result
        finally:
            db.close()

    def pending_order(self):
        """Single consumer only; the host worker holds an exclusive flock."""
        db=self._connect()
        try:
            db.row_factory=sqlite3.Row
            row=db.execute("SELECT i.* FROM production_inbox i LEFT JOIN production_order_retry r ON r.body_sha256=i.body_sha256 WHERE i.state='pending' AND i.event_type='orderNew' AND coalesce(r.retry_at,0)<=? ORDER BY i.received_at,i.body_sha256 LIMIT 1",(int(time.time()),)).fetchone()
            if row is None: return None
            result=dict(row)
            if self.codec is not None:
                result['payload']=self.codec.open(result['payload'],result['body_sha256'])
            return result
        finally:
            db.close()

    def finish_order(self,digest,state):
        import re
        if not isinstance(digest,str) or not re.fullmatch("[a-f0-9]{64}",digest) or state not in ("done","review"):
            raise ValueError("invalid_disposition")
        db=self._connect()
        try:
            db.execute("BEGIN IMMEDIATE")
            count=db.execute("UPDATE production_inbox SET state=? WHERE body_sha256=? AND event_type='orderNew' AND state='pending'",(state,digest)).rowcount
            db.commit()
            return count==1
        except BaseException:
            db.rollback()
            raise
        finally:
            db.close()

    def defer_order(self,digest):
        import re
        if not isinstance(digest,str) or not re.fullmatch("[a-f0-9]{64}",digest):
            raise ValueError("invalid_digest")
        db=self._connect()
        try:
            db.execute("BEGIN IMMEDIATE")
            db.execute("INSERT INTO production_order_retry(body_sha256,retry_at) SELECT body_sha256,? FROM production_inbox WHERE body_sha256=? AND state='pending' AND event_type='orderNew' ON CONFLICT(body_sha256) DO UPDATE SET retry_at=excluded.retry_at",(int(time.time())+10,digest))
            db.commit()
        except BaseException:
            db.rollback()
            raise
        finally:
            db.close()

    def claim_reviewed_order(self):
        # Preserve reviewed evidence and use a bounded retry deadline; do
        # not reset every reviewed row to pending or replay terminal orders.
        if self.scope==LEGACY_SCOPE:raise ValueError("scoped_recovery_required")
        db=self._connect()
        try:
            db.row_factory=sqlite3.Row;now=int(time.time())
            db.execute("BEGIN IMMEDIATE")
            row=db.execute("SELECT i.* FROM production_inbox i LEFT JOIN production_order_retry r ON r.body_sha256=i.body_sha256 WHERE i.state='review' AND i.event_type='orderNew' AND i.provider_timestamp>=? AND i.provider_timestamp<=? AND coalesce(r.retry_at,0)<=? ORDER BY coalesce(r.retry_at,0),i.received_at,i.body_sha256 LIMIT 1",(now-86400,now+30,now)).fetchone()
            if row is None:db.commit();return None
            db.execute("INSERT INTO production_order_retry(body_sha256,retry_at) VALUES(?,?) ON CONFLICT(body_sha256) DO UPDATE SET retry_at=excluded.retry_at",(row["body_sha256"],now+60))
            db.commit()
            result=dict(row);result["payload"]=self.codec.open(result["payload"],result["body_sha256"])
            return result
        except BaseException:
            db.rollback();raise
        finally:db.close()

    def finish_reviewed_order(self,digest):
        import re
        if self.scope==LEGACY_SCOPE or not isinstance(digest,str) or not re.fullmatch("[a-f0-9]{64}",digest):raise ValueError("invalid_review")
        db=self._connect()
        try:
            db.execute("BEGIN IMMEDIATE")
            count=db.execute("UPDATE production_inbox SET state='done' WHERE body_sha256=? AND event_type='orderNew' AND state='review'",(digest,)).rowcount
            db.commit();return count==1
        except BaseException:
            db.rollback();raise
        finally:db.close()

    def pending_cancel(self):
        db=self._connect()
        try:
            db.row_factory=sqlite3.Row
            row=db.execute("SELECT i.* FROM production_inbox i LEFT JOIN production_cancel_retry r ON r.body_sha256=i.body_sha256 WHERE i.state='pending' AND i.event_type='orderCancel' AND coalesce(r.retry_at,0)<=? ORDER BY i.received_at,i.body_sha256 LIMIT 1",(int(time.time()),)).fetchone()
            if row is None:return None
            result=dict(row)
            if self.codec is not None:
                result["payload"]=self.codec.open(result["payload"],result["body_sha256"])
            return result
        finally:
            db.close()

    def finish_cancel(self,digest,state):
        import re
        if not isinstance(digest,str) or not re.fullmatch("[a-f0-9]{64}",digest) or state not in ("done","review"):
            raise ValueError("invalid_disposition")
        db=self._connect()
        try:
            db.execute("BEGIN IMMEDIATE")
            count=db.execute("UPDATE production_inbox SET state=? WHERE body_sha256=? AND event_type='orderCancel' AND state='pending'",(state,digest)).rowcount
            db.commit()
            return count==1
        except BaseException:
            db.rollback()
            raise
        finally:
            db.close()

    def defer_cancel(self,digest):
        import re
        if not isinstance(digest,str) or not re.fullmatch("[a-f0-9]{64}",digest):
            raise ValueError("invalid_digest")
        db=self._connect()
        try:
            db.execute("BEGIN IMMEDIATE")
            db.execute("INSERT INTO production_cancel_retry(body_sha256,retry_at) SELECT body_sha256,? FROM production_inbox WHERE body_sha256=? AND state='pending' AND event_type='orderCancel' ON CONFLICT(body_sha256) DO UPDATE SET retry_at=excluded.retry_at",(int(time.time())+10,digest))
            db.commit()
        except BaseException:
            db.rollback()
            raise
        finally:
            db.close()

    def reserve_native_recovery(self,rows,now,interval,*,lane='native'):
        if lane not in ('native','own_code','preparation','external_stage','external_completion'):raise ValueError('recovery_lane')
        prefix='' if lane=='native' else lane+':'
        # Durable per-order cooldown and a global bound of one fallback GET
        # every five seconds, even when the service restarts.
        db=self._connect()
        try:
            db.execute("BEGIN IMMEDIATE")
            last=db.execute("SELECT retry_at FROM production_native_recovery WHERE order_id=?",(prefix+'global',)).fetchone()
            if last is not None and last[0]>now:
                db.commit();return None
            eligible=[]
            for row in rows:
                oid=exact_native_id(row["oid"])
                due=db.execute("SELECT retry_at FROM production_native_recovery WHERE order_id=?",(prefix+oid,)).fetchone()
                if due is None or due[0]<=now:
                    eligible.append((due[0] if due else 0,oid,row))
            if not eligible:
                db.commit();return None
            _,oid,row=min(eligible,key=lambda v:(v[0],v[1]))
            for key,when in ((prefix+oid,now+interval),(prefix+"global",now+5)):
                db.execute("INSERT INTO production_native_recovery(order_id,retry_at) VALUES(?,?) ON CONFLICT(order_id) DO UPDATE SET retry_at=excluded.retry_at",(key,when))
            db.execute("DELETE FROM production_native_recovery WHERE retry_at<?",(now-86400,))
            db.commit();return row
        finally:db.close()

    def original_finance_event(self,oid,digest):
        """Read exactly the encrypted original referenced by the scoped ledger."""
        if self.scope.connection_id is None or self.codec is None:
            raise InboxUnavailable("scoped_encrypted_inbox_required")
        if not isinstance(digest,str) or len(digest)!=64 or any(c not in "0123456789abcdef" for c in digest):
            raise ValueError("event_digest")
        db=self._connect()
        try:
            db.row_factory=sqlite3.Row
            row=db.execute("SELECT * FROM production_inbox WHERE order_id=? AND body_sha256=? AND event_type='orderNew' AND app_id=? AND app_shop_id=? AND shop_id=? LIMIT 1",
                (exact_native_id(oid),digest,*self.scope.provider_identity)).fetchone()
            if row is None:return None
            result=dict(row)
            result["payload"]=self.codec.open(result["payload"],result["body_sha256"])
            return result
        finally:db.close()

    def original_native_event(self,oid,kind):
        if kind not in ("orderNew","deliveryStatus","orderFinish"):raise ValueError("event_kind")
        db=self._connect()
        try:
            db.row_factory=sqlite3.Row
            row=db.execute("SELECT * FROM production_inbox WHERE order_id=? AND event_type=? ORDER BY provider_timestamp DESC,received_at DESC,body_sha256 DESC LIMIT 1",(exact_native_id(oid),kind)).fetchone()
            if row is None:return None
            result=dict(row)
            if self.codec is not None:
                result["payload"]=self.codec.open(result["payload"],result["body_sha256"])
            return result
        finally:db.close()

    def pending_partner(self):
        db=self._connect()
        try:
            db.row_factory=sqlite3.Row
            row=db.execute("SELECT i.* FROM production_inbox i LEFT JOIN production_partner_retry r ON r.body_sha256=i.body_sha256 WHERE i.state='pending' AND i.event_type IN ('deliveryStatus','orderFinish') AND coalesce(r.retry_at,0)<=? ORDER BY i.received_at,i.body_sha256 LIMIT 1",(int(time.time()),)).fetchone()
            if row is None:return None
            result=dict(row)
            if self.codec is not None:
                result["payload"]=self.codec.open(result["payload"],result["body_sha256"])
            return result
        finally:
            db.close()

    def finish_partner(self,digest,state):
        import re
        if not isinstance(digest,str) or not re.fullmatch("[a-f0-9]{64}",digest) or state not in ("done","review"):
            raise ValueError("invalid_disposition")
        db=self._connect()
        try:
            db.execute("BEGIN IMMEDIATE")
            count=db.execute("UPDATE production_inbox SET state=? WHERE body_sha256=? AND event_type IN ('deliveryStatus','orderFinish') AND state='pending'",(state,digest)).rowcount
            if count==1:
                db.execute("DELETE FROM production_partner_retry WHERE body_sha256=?",(digest,))
            db.commit()
            return count==1
        except BaseException:
            db.rollback()
            raise
        finally:
            db.close()

    def defer_partner(self,digest):
        import re
        if not isinstance(digest,str) or not re.fullmatch("[a-f0-9]{64}",digest):
            raise ValueError("invalid_digest")
        db=self._connect()
        try:
            db.execute("BEGIN IMMEDIATE")
            count=db.execute("INSERT INTO production_partner_retry(body_sha256,retry_at) SELECT body_sha256,? FROM production_inbox WHERE body_sha256=? AND state='pending' AND event_type IN ('deliveryStatus','orderFinish') ON CONFLICT(body_sha256) DO UPDATE SET retry_at=excluded.retry_at",(int(time.time())+30,digest)).rowcount
            db.commit()
            return count==1
        except BaseException:
            db.rollback()
            raise
        finally:
            db.close()
