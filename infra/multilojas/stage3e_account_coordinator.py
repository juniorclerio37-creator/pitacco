"""Private account preparation and routing coordinator, not an HTTP listener.
Callers must be trusted host processes. No implicit activation, fallback or
credential copying. The approved registry is consulted for each new event.
"""
import json, pathlib, time, hmac
from stage3d_credential_stage import Account, stage, decrypt, private
from verify_event import ProductionShopRegistry, InvalidEvent
from shop_scope import ShopScope, LEGACY_SCOPE
from inbox import Inbox
from event_codec import EventCodec
from multishop_inbox import MultiShopInboxRouter

def _literal(value):
    # Metadata only, not tokens or secrets. ASCII hex avoids SQL escaping.
    if not isinstance(value,str) or len(value)>200:raise ValueError("metadata")
    return "convert_from(decode('"+value.encode().hex()+"','hex'),'UTF8')"

class Enrollment:
    def __init__(self,query,root,fetch,clock=time.time):
        self.query=query; self.root=pathlib.Path(root);self.fetch=fetch;self.clock=clock
    def prepare(self,account,secret,name):
        if not isinstance(account,Account):raise ValueError("account")
        c,s=account.connection_id,account.store_id
        r=self.query("SELECT jsonb_build_object('state',c.state,'shop_id',c.external_shop_id,'scope_app',a.app_id,'scope_app_shop',a.app_shop_id,'scope_enabled',coalesce(a.enabled,false),'runtime_active',coalesce(rt.admission_enabled OR rt.native_enabled OR rt.actions_enabled OR rt.print_enabled OR rt.delivery_enabled OR rt.partner_enabled OR rt.own_logistics_enabled,false)) FROM pitacco_private.marketplace_connections_v2 c LEFT JOIN pitacco_private.marketplace_99food_scope_v2 a ON a.connection_id=c.id LEFT JOIN pitacco_private.marketplace_99food_runtime_v2 rt ON rt.connection_id=c.id WHERE c.id='"+c+"'::uuid AND c.store_id='"+s+"'::uuid AND c.provider='99food' AND c.environment='production'")
        if not isinstance(r,dict) or r["state"] not in ("pending","authorized") or r["shop_id"]!=account.shop_id or r["scope_enabled"] or r["runtime_active"]:
            raise ValueError("reservation_unavailable")
        if r["scope_app"] is not None and (r["scope_app"],r["scope_app_shop"])!=(account.app_id,account.app_shop_id):
            raise ValueError("binding_conflict")
        if type(secret) is not bytes or not 16<=len(secret)<=512 or any(not 33<=x<=126 for x in secret):
            raise ValueError("secret")
        def provider_shop(token):
            result=self.fetch("/v1/shop/shop/detail",{"auth_token":token})
            if result.get("errno")!=0:raise ValueError("provider_shop_unconfirmed")
            d=result["data"]
            return {"shop_id":str(d["shop_id"]),"app_shop_id":d["app_shop_id"]}
        dest=self.root/c; names=account.names()
        if dest.exists() or dest.is_symlink():
            # Recovery after an uncertain SQL commit: prove the existing vault
            # and recheck official scope. Never rotate tokens/keys on retry.
            private(dest,0o700,True)
            if not hmac.compare_digest(decrypt(dest/"app-secret.cred",names["app-secret.cred"]),secret):
                raise ValueError("staged_secret_conflict")
            d=json.loads(decrypt(dest/"auth-token.cred",names["auth-token.cred"]))
            if (d.get("app_id"),d.get("app_shop_id"),d.get("shop_id"))!=(account.app_id,account.app_shop_id,account.shop_id) or type(d.get("expiry")) is not int or d["expiry"]<=self.clock()+30:
                raise ValueError("staged_token_unavailable")
            if len(decrypt(dest/"inbox-key.cred",names["inbox-key.cred"]))!=32:
                raise ValueError("inbox_key")
            if provider_shop(d["token"])!={"shop_id":account.shop_id,"app_shop_id":account.app_shop_id}:
                raise ValueError("provider_scope")
        else:
            result=self.fetch("/v1/auth/authtoken/get",{"app_id":account.app_id,"app_shop_id":account.app_shop_id,"app_secret":secret.decode("ascii")})
            if result.get("errno")!=0:raise ValueError("provider_auth_unconfirmed")
            d=result["data"]
            if str(d.get("app_id"))!=account.app_id or d.get("app_shop_id")!=account.app_shop_id:
                raise ValueError("provider_auth_scope")
            stage(self.root,account,secret,d["auth_token"],d["token_expiration_time"],provider_shop,clock=self.clock)
        args=["'"+s+"'::uuid","'"+c+"'::uuid"]+[_literal(x) for x in (account.app_id,account.app_shop_id,account.shop_id,name)]
        rev=self.query("SELECT to_jsonb(pitacco_private.marketplace_99food_prepare_held_v2("+",".join(args)+"))")
        if not isinstance(rev,str):raise RuntimeError("prepare_unconfirmed")
        return {"status":"prepared","connection_id":c,"activated":False}

class RegistryRouter:
    """Trusted host routing core. Do not expose to public HTTP directly.
    A revoked account is denied on next lookup; an already queued event is
    kept for reconciliation, never reassigned. Worker SQL must recheck gates.
    """
    def __init__(self,query,root,queue):
        self.query=query;self.root=pathlib.Path(root);self.queue=pathlib.Path(queue)
    def record(self,raw,signature):
        rows=self.query("SELECT pitacco_private.marketplace_99food_runtime_registry_v2()")
        if not isinstance(rows,list):raise InvalidEvent("registry_unavailable")
        registry=ProductionShopRegistry(rows)
        def secret(connection):
            a=next(r for r in rows if r["connection_id"]==connection)
            account=Account(a["store_id"],connection,a["app_id"],a["app_shop_id"],a["shop_id"])
            private(self.root,0o700,True);private(self.root/connection,0o700,True)
            return decrypt(self.root/connection/"app-secret.cred",account.names()["app-secret.cred"])
        m=registry.verify(raw,signature,secret)
        r=next(r for r in rows if r["connection_id"]==m["connection_id"])
        scope=ShopScope(r["store_id"],r["app_id"],r["app_shop_id"],r["shop_id"],r["connection_id"])
        if scope.provider_identity==LEGACY_SCOPE.provider_identity:raise InvalidEvent("legacy_cutover_required")
        # Recheck the exact metadata immediately before creating/opening queue.
        live=self.query("SELECT pitacco_private.marketplace_99food_runtime_registry_v2()")
        if not isinstance(live,list) or live.count(r)!=1:raise InvalidEvent("registry_changed")
        account=Account(scope.store_id,scope.connection_id,scope.app_id,scope.app_shop_id,scope.shop_id)
        key=decrypt(self.root/scope.connection_id/"inbox-key.cred",account.names()["inbox-key.cred"])
        inbox=Inbox(self.queue,scope=scope,codec=EventCodec(key))
        return MultiShopInboxRouter([r],{scope.connection_id:inbox},secret).record(raw,signature)
