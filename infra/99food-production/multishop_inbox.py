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
        inbox=self.inboxes[m["connection_id"]]
        result=inbox.record(raw,signature,secrets[m["connection_id"]])
        if result.get("recorded") is not True:
            raise InboxUnavailable("inbox_write_unconfirmed")
        return dict(result,connection_id=m["connection_id"],store_id=m["store_id"])
