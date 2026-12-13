"""Queue integration for the independently tested cancellation reconciler."""
import time
from reconcile_cancel_event import reconcile as reconcile_row

def reconcile(inbox,db,reader,*,now=time.time):
    row=inbox.pending_cancel()
    if row is None:return {"status":"empty"}
    try:
        result=reconcile_row(row,db,reader,enabled=True,clock=now)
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
