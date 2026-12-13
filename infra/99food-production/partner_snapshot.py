"""Read-only ordering policy for native 99Food courier events.

A future database adapter must lock and revalidate the exact admitted order
before persisting this display projection. This module does not write to the
database, dispatch a courier, change custody or authorize financial effects.
"""
from partner_logistics import partner_status
from project_order import CANCELLED
from verify_event import APP_ID, APP_SHOP_ID, SHOP_ID, reject_test_marker


def merge_partner_snapshot(previous, event, response):
    reject_test_marker(event)
    reject_test_marker(event.get("data"))
    ts = event.get("timestamp")
    if type(ts) is not int or not 0 < ts <= 253402300799:
        raise ValueError("invalid_timestamp")
    current = partner_status(event, response)
    if current is None:
        return {"status": "not_partner", "snapshot": previous}
    scope = {"app_id": APP_ID, "app_shop_id": APP_SHOP_ID,
             "shop_id": SHOP_ID, "environment": "production"}
    current = {**current, **scope, "provider_timestamp": ts}
    if previous is None:
        return {"status": "advance", "snapshot": current}
    if not isinstance(previous, dict) or any(previous.get(k) != v for k, v in scope.items()) or previous.get("order_id") != current["order_id"]:
        raise ValueError("snapshot_scope")
    prior_ts = previous.get("provider_timestamp")
    if type(prior_ts) is not int or not 0 < prior_ts <= 253402300799:
        raise ValueError("snapshot_timestamp")
    prior_status = previous.get("provider_order_status")
    new_status = current["provider_order_status"]
    prior_terminal = prior_status == 600 or prior_status in CANCELLED
    new_terminal = new_status == 600 or new_status in CANCELLED
    if prior_terminal:
        # Never overwrite terminal proof with nonterminal or conflicting proof.
        return {"status": "duplicate" if new_status == prior_status else "review",
                "snapshot": previous}
    if new_terminal:
        # A fresh official detail can confirm completion even if the trigger
        # was an old delivery event. Its timestamp must not rewind the cursor.
        current["provider_timestamp"] = max(ts, prior_ts)
        return {"status": "advance", "snapshot": current}
    if ts < prior_ts:
        return {"status": "stale", "snapshot": previous}
    if ts == prior_ts:
        same = all(previous.get(k) == current[k] for k in
                   ("provider_delivery_status", "provider_order_status", "state"))
        return {"status": "duplicate" if same else "review", "snapshot": previous}
    # A later reassignment can legitimately lower the numeric delivery status.
    # Use the event timestamp, not the numeric code as an ordering surrogate.
    return {"status": "advance", "snapshot": current}
