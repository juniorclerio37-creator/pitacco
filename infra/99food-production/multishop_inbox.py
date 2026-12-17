"""Staged router for independently authorized, encrypted per-account inboxes.

No HTTP listener or provider ACK. The host must provision and validate every
downstream worker, secret and token separately before using this in production.
"""
from verify_event import ProductionShopRegistry
from inbox import InboxUnavailable
from shop_scope import ShopScope

class MultiShopInboxRouter:
    def __init__(self,records,inboxes,resolve_secret):
        self.registry=ProductionShopRegistry(records)
        self.inboxes=dict(inboxes)
        self.cutovers={r['connection_id']:r.get('cutover') for r in records}
        self.resolve_secret=resolve_secret
        if set(self.inboxes)!={r["connection_id"] for r in records}:
            raise InboxUnavailable("inbox_registry_mismatch")
        for row in records:
            scope=ShopScope(row["store_id"],row["app_id"],row["app_shop_id"],row["shop_id"],row["connection_id"])
            inbox=self.inboxes[scope.connection_id]
            if inbox.scope!=scope or inbox.codec is None:
                raise InboxUnavailable("inbox_scope_mismatch")

    def record(self,raw,signature):
        # Resolve only the registered account and do not expose a secret in
        # the result. Reverify before the exact queue's durable write.
        secrets={}
        def resolve(connection):
            if connection not in secrets:
                secrets[connection]=self.resolve_secret(connection)
            return secrets[connection]
        m=self.registry.verify(raw,signature,resolve)
        cutover=self.cutovers[m['connection_id']]
        if cutover is not None and (type(cutover) is not int or m['timestamp']<cutover):
            from verify_event import InvalidEvent
            raise InvalidEvent('before_cutover')
        inbox=self.inboxes[m["connection_id"]]
        result=inbox.record(raw,signature,secrets[m["connection_id"]])
        if result.get("recorded") is not True:
            raise InboxUnavailable("inbox_write_unconfirmed")
        return dict(result,connection_id=m["connection_id"],store_id=m["store_id"])

class HybridInbox:
    """Legacy + scoped ingress without fallback after a signature failure.

    The receiver process has no database or Docker access. A separate root
    provisioning step must export the verified, non-secret registry snapshot.
    """
    def __init__(self,legacy,scoped):
        self.legacy=legacy
        self.scoped=scoped
        self.codec=getattr(legacy,"codec",None)
        if self.codec is None:raise InboxUnavailable("encrypted_legacy_required")

    def record(self,raw,signature,secret):
        from verify_event import decode_event,exact_id,APP_ID,APP_SHOP_ID
        event=decode_event(raw)
        if exact_id(event.get("app_id"))==APP_ID and event.get("app_shop_id")==APP_SHOP_ID:
            return self.legacy.record(raw,signature,secret)
        return self.scoped.record(raw,signature)
