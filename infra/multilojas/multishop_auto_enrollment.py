"""Check approved 99Food reservations; never bind through an undocumented API.

One attempt per run. The existing coordinator verifies the official token/shop,
encrypts a distinct vault, and prepares held SQL. The separate existing
activation timer is the only component that can turn on the production gates.
"""
import fcntl
import json
import os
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

def main():
    if os.geteuid() != 0:
        raise ValueError("root_required")
    os.umask(0o077)
    if os.environ.get("PITACCO_99FOOD_AUTO_ENROLLMENT_ENABLED") != "true" or not healthy():
        print("99FOOD_AUTO_ENROLLMENT_DISABLED")
        return
    check_private(ROOT, 0o700, True)
    # Cooperate with the existing host token cache and its 30-second throttle.
    lock_path = ROOT / ".enrollment.lock"
    fd = os.open(lock_path, os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    with os.fdopen(fd, "rb") as lock:
        check_private(lock_path, 0o600)
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            print("99FOOD_AUTO_ENROLLMENT_BUSY")
            return
        gate = ROOT / "last-auth-get"
        if gate.exists() or gate.is_symlink():
            check_private(gate, 0o600)
            if time.time() - float(gate.read_text()) < 30:
                print("99FOOD_AUTO_ENROLLMENT_COOLDOWN")
                return
        def limited_fetch(path, params):
            if path == GET_TOKEN:
                gate.write_text(str(time.time()))
                gate.chmod(0o600)
            return fetch_json(path, params)
        status = run_once(Database(), get_secret=lambda: decrypt(ROOT / "app-secret.cred", APP_NAME),
                          root=ROOT / "accounts", fetch=limited_fetch)
        print("99FOOD_AUTO_ENROLLMENT " + json.dumps({"status": status}), flush=True)

if __name__ == "__main__":
    try:
        main()
    except Exception:
        raise SystemExit("99FOOD_AUTO_ENROLLMENT_BLOCKED") from None
