"""Bounded verified retry of the existing production admission contract.

No schema change or relaxed financial rules. One fresh retry after a review
before any database admission attempt. The current strict legacy validator
must approve both official observations before its existing RPC is invoked.
"""
import time
from financial_omission import complete_missing_finance
from operational_admission import operational_detail

def admission_with_verified_retry(legacy,row,reader,admit,*,enabled=False,now=time.time,recover_accepted=False):
    attempted=False
    last_detail=None
    def tracked_admit(*args):
        nonlocal attempted
        attempted=True
        return admit(*args)
    class ObservedReader:
        def detail(self,oid):
            nonlocal last_detail
            last_detail=reader.detail(oid)
            return last_detail
    result=legacy(row,ObservedReader(),tracked_admit,enabled=enabled,now=now,recover_accepted=recover_accepted)
    if attempted or enabled is not True or result.get("status")!="review" or last_detail is None:
        return result
    # Invalid identity, terminal orders or refunds are not reopened.
    oid=row.get("order_id")
    try:
        op=operational_detail(last_detail,oid)
        if op["status"] not in (100,200):return result
        if int(now())-row["provider_timestamp"]>(86400 if recover_accepted and op["status"]==200 else 250):
            return result
        # Validate original envelope before any extra API reads.
        cached=complete_missing_finance(row,last_detail,now=int(now()))
    except ValueError:
        return result
    class RetryReader:
        # Reuse the last official observation and fetch at most one more
        # detail. A review must not delay every later order by two extra GETs.
        used=False
        def detail(self,oid):
            if not self.used:
                self.used=True
                return cached
            return complete_missing_finance(row,reader.detail(oid),now=int(now()))
    # No catch around the database operation: uncertain writes must be
    # handled by the existing durable deduplication/retry path.
    return legacy(row,RetryReader(),tracked_admit,enabled=True,now=now,recover_accepted=recover_accepted)
