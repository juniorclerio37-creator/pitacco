"""Build receiver from systemd credentials only (no database/Docker access).

Registry and credential names are supplied by an operator after read-only
host validation. Existing receiver remains unchanged when opt-in is absent.
"""
import json
import os
from pathlib import Path
from verify_event import ProductionShopRegistry,unique_object,invalid_constant
from shop_scope import ShopScope,LEGACY_SCOPE
from event_codec import EventCodec
from inbox import Inbox
from multishop_inbox import MultiShopInboxRouter
from multishop_registry_gate import CurrentRegistryInbox,registry

def build_inbox(legacy,credentials,directory,*,lookup=None,ingress=None):
    if os.environ.get("PITACCO_99FOOD_MULTISHOP_RECEIVER_ENABLED")!="true":
        return legacy
    if os.environ.get("PITACCO_99FOOD_MULTISHOP_DYNAMIC_INGRESS")=="true":
        # The primary path never touches the broker, even if it is down.
        from multishop_inbox import HybridInbox
        from multishop_ingress import IngressClient
        return HybridInbox(legacy,ingress if ingress is not None else IngressClient())
    raw=(credentials/"pitacco-99food-multishop-registry").read_bytes()
    if len(raw)>1048576:raise ValueError("registry_size")
    rows=json.loads(raw,object_pairs_hook=unique_object,parse_constant=invalid_constant)
    if not isinstance(rows,list) or len(rows)>3000:raise ValueError("registry_format")
    ProductionShopRegistry(rows)
    queues={};secrets={}
    for r in rows:
        s=ShopScope(r["store_id"],r["app_id"],r["app_shop_id"],r["shop_id"],r["connection_id"])
        if s.provider_identity==LEGACY_SCOPE.provider_identity:raise ValueError("legacy_cutover_required")
        if type(r.get("cutover")) is not int or r["cutover"]<=0:raise ValueError("cutover_required")
        key=(credentials/("pitacco-99food-production-inbox-key-"+s.connection_id)).read_bytes()
        secret=(credentials/("pitacco-99food-production-app-secret-"+s.connection_id)).read_bytes()
        if not 16<=len(secret)<=512:raise ValueError("secret_required")
        secrets[s.connection_id]=secret
        queues[s.connection_id]=Inbox(directory,codec=EventCodec(key),scope=s)
    # The static systemd credential controls which encrypted queues exist;
    # the live local gate separately controls which may receive new events.
    if lookup is None:
        socket_path=Path("/run/pitacco-99food-multishop/registry.sock")
        lookup=lambda:registry(socket_path)
    return CurrentRegistryInbox(legacy,MultiShopInboxRouter(rows,queues,secrets.__getitem__),rows,lookup)

