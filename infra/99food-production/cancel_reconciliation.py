"""Reconcile incoming cancellation against fresh official detail.
Never resends provider actions; scope and terminal status are independent
of item pricing or refund changes in a cancelled order.
"""
import hashlib
import time
from verify_event import APP_ID,APP_SHOP_ID,SHOP_ID,decode_event,exact_id,reject_test_marker
from project_order import CANCELLED,field,obj,integer,request_id

def reconcile(inbox,db,reader,*,now=time.time):
    row=inbox.pending_cancel()
    if row is None:return {"status":"empty"}
    raw=row["payload"];digest=row["body_sha256"]
    if not isinstance(raw,bytes) or hashlib.sha256(raw).hexdigest()!=digest:
        raise ValueError("event_integrity")
    e=decode_event(raw)
    oid=exact_id(row["order_id"])
    if (row["app_id"],row["app_shop_id"],row["shop_id"])!=(APP_ID,APP_SHOP_ID,SHOP_ID) or row["event_type"]!="orderCancel" or e["type"]!="orderCancel" or exact_id(e["app_id"])!=APP_ID or e["app_shop_id"]!=APP_SHOP_ID or exact_id(e["data"]["order_id"])!=oid or e["timestamp"]!=row["provider_timestamp"]:
        raise ValueError("event_scope")
    reject_test_marker(e);reject_test_marker(e["data"])
    rid=request_id(oid)
    if db.admitted(oid,rid) is not True:
        status="review"
    else:
        response=obj(reader.detail(oid),"response")
        if type(response.get("errno")) is not int or response["errno"]!=0:
            raise ValueError("provider_error")
        d=obj(response.get("data"),"data");i=obj(d.get("order_info",{}),"order_info")
        reject_test_marker(d);reject_test_marker(i)
        shop=obj(field(d,i,"shop"),"shop")
        if exact_id(field(d,i,"order_id"))!=oid or exact_id(shop.get("shop_id"))!=SHOP_ID or shop.get("app_shop_id")!=APP_SHOP_ID or field(d,i,"country")!="BR":
            raise ValueError("detail_scope")
        provider_status=integer(field(d,i,"status"),"status")
        if provider_status not in CANCELLED:
            # Provider has not confirmed cancellation; keep durable event for retry.
            return {"status":"awaiting_confirmation"}
        result=db.reconcile_cancel(oid,rid,provider_status,int(now()))
        status=result.get("status")
        if status not in ("cancelled","duplicate","review","not_admitted"):
            raise ValueError("cancel_unconfirmed")
        # Review may require a temporary competing action to finish. Preserve it
        # in the pending queue, rather than acknowledging a local completion.
        if status=="review":return {"status":"cancel_review_pending"}
    if not inbox.finish_cancel(digest,"done" if status in ("cancelled","duplicate") else "review"):
        raise RuntimeError("cancel_disposition_unconfirmed")
    return {"status":status}
