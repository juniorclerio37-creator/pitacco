"""Read-only 99Food official reconciliation; never sends a provider mutation."""
import fcntl
import json
import os
import time
from pathlib import Path
from database_adapter import Database, uid
from provider_reader import ProductionReader
from token_reader import read_token
from project_order import project
from verify_event import exact_id

STATE = Path("/var/lib/pitacco-99food-production/official-completion-checks.json")
LOCK = "/run/lock/pitacco-99food-official-completion.lock"

def candidates(db):
    return db.query("""SELECT coalesce(jsonb_agg(row_to_json(q)), '[]'::jsonb)
FROM (
 SELECT d.id AS delivery, a.provider_order_id AS external,
 o.receipt->>'external_order_number' AS pedido
 FROM public.deliveries d
 JOIN public.orders o ON o.id=d.order_id AND o.store_id=d.store_id
 JOIN pitacco_private.food99_production_admissions a ON a.order_id=o.id
 AND a.store_id=o.store_id AND a.request_id=o.request_id
 AND a.provider_order_id=o.receipt->>'external_order_id'
 WHERE d.store_id='8732707e-e0e4-47af-b930-3e7d2d9042b9'
 AND d.source='99food' AND d.logistics_provider='loja'
 AND o.source='99food' AND o.status='accepted'
 AND o.receipt->>'environment'='production' AND o.receipt->>'logistics'='loja'
 AND (d.status='retirada' OR (d.status='pendente' AND d.courier_id IS NULL
 AND d.created_at < now()-interval '2 minutes'))
 AND NOT EXISTS (SELECT 1 FROM pitacco_private.own_delivery_returns r WHERE r.delivery_id=d.id)
 ORDER BY d.created_at
) q""")

def reconcile(db, reader, row, clock=time.time):
    oid = exact_id(row["external"])
    started = clock()
    p = project(reader.detail(oid), oid)
    observed = clock()
    if not 0 <= observed-started <= 25:
        return "stale"
    if p["mode"] != "own":
        return "scope_review"
    if p["provider_status"] != 600:
        return "active"
    return db.query("SELECT to_jsonb(pitacco_private.food99_prod_reconcile_external_completion("
        + uid(row["delivery"]) + ",'" + oid + "',600," + str(int(observed)) + "))")

def run():
    os.umask(0o077)
    with open(LOCK, "a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return
        db = Database()
        rows = candidates(db)
        try:
            checked = json.loads(STATE.read_text())
            if not isinstance(checked, dict):
                checked = {}
        except (OSError, ValueError):
            checked = {}
        # Persist round-robin priority across executions. Only active IDs.
        checked = {r["delivery"]: checked.get(r["delivery"], 0) for r in rows}
        now = time.time()
        due = sorted((r for r in rows if now-checked[r["delivery"]] >= 20),
                     key=lambda r: checked[r["delivery"]])
        reader = ProductionReader(read_token)
        for r in due[:3]:
            checked[r["delivery"]] = time.time()
            try:
                result = reconcile(db, reader, r)
                print("99FOOD", r["pedido"], result, flush=True)
            except Exception as exc:
                print("99FOOD", r["pedido"], type(exc).__name__, flush=True)
        tmp = STATE.with_suffix(".tmp")
        tmp.write_text(json.dumps(checked))
        os.replace(tmp, STATE)

if __name__ == "__main__":
    run()
