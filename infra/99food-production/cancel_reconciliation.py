"""Queue integration for the independently tested cancellation reconciler."""
import time
from reconcile_cancel_event import reconcile as reconcile_row
from shop_scope import LEGACY_SCOPE

def reconcile(inbox,db,reader,*,now=time.time,scope=LEGACY_SCOPE):
    if any(getattr(x,'scope',LEGACY_SCOPE)!=scope for x in (inbox,db,reader)):
        raise ValueError('adapter_scope')
    row=inbox.pending_cancel()
    if row is None:return {"status":"empty"}
    try:
        result=reconcile_row(row,db,reader,enabled=True,clock=now,scope=scope)
    except (RuntimeError, OSError, TimeoutError):
        if not inbox.defer_cancel(row["body_sha256"]):
            raise RuntimeError("retry_unconfirmed")
        return {"status":"deferred"}
    except ValueError:
        if not inbox.finish_cancel(row["body_sha256"],"review"):
            raise RuntimeError("review_unconfirmed")
        return {"status":"review"}
    status=result["status"]
    digest=row["body_sha256"]
    if status in ("cancelled","duplicate","review"):
        if not inbox.finish_cancel(digest,"done" if status in ("cancelled","duplicate") else "review"):
            raise RuntimeError("cancel_disposition_unconfirmed")
    elif status=="deferred":
        # Keep the original event durable; do not let one delayed provider
        # confirmation starve later cancellation events.
        inbox.defer_cancel(digest)
    return result
