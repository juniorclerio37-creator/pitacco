"""Bounded production POST transport, with no redirects or retries.
Confirm, ready and merchant cancellation require durable worker reservation.
"""
import json
import ssl
import urllib.request
from provider_reader import BASE, NoRedirect, token_value, ProviderError
from verify_event import exact_id, unique_object, invalid_constant

PATHS=frozenset(("/v1/order/order/confirm","/v1/order/order/ready","/v1/order/order/cancel"))

class ProductionWriter:
    def __init__(self,read_token,opener=None):
        self.read_token=read_token
        self.opener=opener or urllib.request.build_opener(
            urllib.request.ProxyHandler({}),NoRedirect(),
            urllib.request.HTTPSHandler(context=ssl.create_default_context()))

    def send(self,path,params):
        if path not in PATHS or not isinstance(params,dict):
            raise ValueError("unsupported_mutation")
        if path.endswith("/cancel"):
            from order_actions import REASONS
            if set(params) not in ({"order_id","reason_id"},{"order_id","reason_id","reason"}) or type(params.get("reason_id")) is not int or params["reason_id"] not in REASONS:
                raise ValueError("invalid_reason")
            reason=params.get("reason")
            if reason is not None and (not isinstance(reason,str) or not 1<=len(reason.strip())<=200):
                raise ValueError("invalid_reason")
            if params["reason_id"]==1080 and not reason:
                raise ValueError("invalid_reason")
        elif set(params)!={"order_id"}:
            raise ValueError("unsupported_mutation")
        oid=int(exact_id(params["order_id"]))
        body=json.dumps({"auth_token":token_value(self.read_token()),**params,"order_id":oid},
                        separators=(",",":")).encode()
        request=urllib.request.Request(BASE+path,data=body,method="POST",
            headers={"Content-Type":"application/json","Accept":"application/json",
                     "User-Agent":"Pitacco-Production/1.0"})
        try:
            with self.opener.open(request,timeout=10) as response:
                if response.status!=200:raise ValueError("http")
                raw=response.read(1048577)
            if len(raw)>1048576:raise ValueError("size")
            result=json.loads(raw,object_pairs_hook=unique_object,parse_constant=invalid_constant)
            if not isinstance(result,dict) or type(result.get("errno")) is not int:
                raise ValueError("schema")
            return {"errno":result["errno"],"data":result.get("data")}
        except Exception:
            # Do not expose the request body, token, URL, or provider response.
            raise ProviderError("mutation_uncertain") from None
