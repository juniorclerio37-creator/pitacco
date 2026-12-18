"""Check approved 99Food reservations; never bind through an undocumented API.

One attempt per run. The existing coordinator verifies the official token/shop,
encrypts a distinct vault, and prepares held SQL. The separate existing
activation timer is the only component that can turn on the production gates.
"""
import contextlib
import fcntl
import json
import os
import math
import time
from pathlib import Path
from database_adapter import Database, uid
from stage3d_credential_stage import Account
from stage3e_account_coordinator import Enrollment, _literal
from cache_current_token import ROOT, APP_NAME, decrypt, check_private
from provider_reader import fetch_json, GET_TOKEN, GET_STORE
from multishop_auto_activation import healthy
from verify_event import APP_ID

LEGACY_SHOP = "5764608224175853542"
CLAIM = "SELECT coalesce(pitacco_private.marketplace_99food_enrollment_claim_v2(),'null'::jsonb)"
# Read-only hint matching enrollment_claim_v2. It is not authorization:
# the existing transaction still claims and rechecks the current review.
ELIGIBLE = """SELECT to_jsonb(EXISTS(
 SELECT 1 FROM pitacco_private.marketplace_connections_v2 c
 JOIN pitacco_private.marketplace_99food_review_v2 r ON r.connection_id=c.id
 LEFT JOIN pitacco_private.marketplace_99food_enrollment_attempt_v2 a ON a.connection_id=c.id
 WHERE c.provider='99food' AND c.environment='production' AND c.state='pending'
 AND c.external_shop_id<>'5764608224175853542'
 AND r.decision='awaiting' AND coalesce(r.expires_at,r.reviewed_at+interval '7 days')>clock_timestamp()
 AND EXISTS(SELECT 1 FROM pitacco_private.platform_owner o WHERE o.user_id=r.reviewed_by)
 AND NOT EXISTS(SELECT 1 FROM pitacco_private.marketplace_99food_invite_queue_v2 q WHERE q.connection_id=c.id)
 AND (a.connection_id IS NULL OR a.reviewed_at<>r.reviewed_at OR a.next_attempt_at<=clock_timestamp())
))"""
PREPARE_PREFIX = "SELECT to_jsonb(pitacco_private.marketplace_99food_prepare_held_v2("

def prepare_one(db, row, *, secret, root, fetch=fetch_json, enroll=Enrollment):
    if not isinstance(row, dict) or set(row) != {"connection_id", "store_id", "shop_id", "claim"}:
        raise ValueError("claim_format")
    c, s, shop, claim = (row[k] for k in ("connection_id", "store_id", "shop_id", "claim"))
    uid(claim)
    if APP_ID != "5764607618813790295" or shop == LEGACY_SHOP:
        raise ValueError("legacy_or_app_scope")
    account = Account(s, c, APP_ID, c, shop)
    name = "99Food - " + shop
    verified = False

    def scoped_fetch(path, params):
        nonlocal name, verified
        if path == GET_TOKEN:
            if set(params) != {"app_id", "app_shop_id", "app_secret"} or params["app_id"] != APP_ID or params["app_shop_id"] != c:
                raise ValueError("token_scope")
        elif path != GET_STORE:
            raise ValueError("unsupported_endpoint")
        result = fetch(path, params)
        if path == GET_STORE and result.get("errno") == 0:
            d = result["data"]
            if str(d.get("shop_id")) != shop or d.get("app_shop_id") != c:
                raise ValueError("provider_scope")
            verified = True
            raw = d.get("shop_name") or d.get("name")
            if isinstance(raw, str):
                clean = " ".join("".join(ch if ch.isprintable() else " " for ch in raw).split())[:200]
                if clean:
                    name = clean
        return result

    def guarded_query(sql):
        if sql.startswith(PREPARE_PREFIX) and sql.endswith("))"):
            if not verified:
                raise ValueError("official_verification_required")
            args = [uid(s), uid(c)] + [_literal(x) for x in (APP_ID, c, shop, name)] + [uid(claim)]
            return db.query("SELECT to_jsonb(pitacco_private.marketplace_99food_prepare_reviewed_v2(" + ",".join(args) + "))")
        # Only the coordinator's read-only reservation lookup is permitted.
        if not sql.startswith("SELECT jsonb_build_object('state',c.state,"):
            raise ValueError("unexpected_coordinator_query")
        return db.query(sql)

    out = enroll(guarded_query, root, scoped_fetch).prepare(account, secret, name)
    if not verified or out != {"status": "prepared", "connection_id": c, "activated": False}:
        raise ValueError("prepare_unconfirmed")

def run_once(db, *, get_secret, root, fetch=fetch_json, enroll=Enrollment):
    if not db.admission_privacy_ready():
        return "privacy_blocked"
    row = db.query(CLAIM)
    if row is None:
        return "idle"
    try:
        prepare_one(db, row, secret=get_secret(), root=root, fetch=fetch, enroll=enroll)
        return "prepared"
    except Exception:
        # No exception detail or identifiers in system logs; leave reservation
        # and encrypted files untouched, and let the queue cooldown elapse.
        if isinstance(row, dict):
            try:
                db.query("SELECT to_jsonb(pitacco_private.marketplace_99food_enrollment_unconfirmed_v2(" + uid(row["connection_id"]) + "," + uid(row["claim"]) + "))")
            except Exception:
                pass
        return "unconfirmed"

@contextlib.contextmanager
def exclusive_lock(path, *, wait_seconds=0):
    """Never queue a blocking flock ahead of order workers."""
    fd = os.open(path, os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    with os.fdopen(fd, "rb") as lock:
        check_private(path, 0o600)
        deadline = time.monotonic() + wait_seconds
        while True:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    yield None
                    return
                time.sleep(min(0.1, remaining))
        yield lock

def host_cycle(db, *, root, get_secret, fetch=fetch_json, wait_seconds=2):
    check_private(root, 0o700, True)
    # Serialize automatic preparations, not the legacy order workers.
    with exclusive_lock(root / ".auto-enrollment.lock") as auto_lock:
        if auto_lock is None:
            return "busy"
        if not db.admission_privacy_ready():
            return "privacy_blocked"
        eligible = db.query(ELIGIBLE)
        if type(eligible) is not bool:
            raise ValueError("enrollment_queue_unconfirmed")
        if not eligible:
            return "idle"

        # No claim before the shared authentication lock and cooldown are
        # available: a failed claim would postpone this review for ten minutes.
        with exclusive_lock(root / ".enrollment.lock", wait_seconds=wait_seconds) as auth_lock:
            if auth_lock is None:
                return "busy"
            gate = root / "last-auth-get"
            if gate.exists() or gate.is_symlink():
                check_private(gate, 0o600)
                previous = float(gate.read_text())
                now = time.time()
                if not math.isfinite(previous) or not 0 <= previous <= now:
                    raise ValueError("invalid_auth_gate")
                if now - previous < 30:
                    return "cooldown"
            released = False

            def release_auth():
                nonlocal released
                if not released:
                    fcntl.flock(auth_lock, fcntl.LOCK_UN)
                    released = True

            def limited_fetch(path, params):
                if path == GET_TOKEN:
                    if released:
                        raise ValueError("duplicate_auth")
                    gate.write_text(str(time.time()))
                    gate.chmod(0o600)
                    # Preserve the existing cross-process authentication lock
                    # through the official token request, then release it
                    # before shop reads, encryption and final SQL.
                    try:
                        return fetch(path, params)
                    finally:
                        release_auth()
                if path == GET_STORE:
                    # Recovery of an already staged vault may not need GET_TOKEN.
                    release_auth()
                    return fetch(path, params)
                raise ValueError("unsupported_endpoint")

            # Recheck privacy and claim atomically in the existing SQL flow.
            return run_once(db, get_secret=get_secret, root=root / "accounts",
                            fetch=limited_fetch)

def main():
    if os.geteuid() != 0:
        raise ValueError("root_required")
    os.umask(0o077)
    if os.environ.get("PITACCO_99FOOD_AUTO_ENROLLMENT_ENABLED") != "true" or not healthy():
        print("99FOOD_AUTO_ENROLLMENT_DISABLED")
        return
    status = host_cycle(Database(), root=ROOT,
                        get_secret=lambda: decrypt(ROOT / "app-secret.cred", APP_NAME))
    print("99FOOD_AUTO_ENROLLMENT " + json.dumps({"status": status}), flush=True)

if __name__ == "__main__":
    try:
        main()
    except Exception:
        raise SystemExit("99FOOD_AUTO_ENROLLMENT_BLOCKED") from None

