"""Production API client. The transport has no mutation endpoints.

Token lifecycle is separate from order projection. Never log the URL because
the documented API puts its credentials in query parameters.
"""
import json
import ssl
import urllib.error
import urllib.parse
import urllib.request

from verify_event import exact_id, unique_object, invalid_constant
from shop_scope import LEGACY_SCOPE

BASE="https://openapi.99food.com"
GET_TOKEN="/v1/auth/authtoken/get"
GET_STORE="/v1/shop/shop/detail"
GET_ORDER="/v1/order/order/detail"


class ProviderError(RuntimeError):
    def __init__(self, code):
        self.code=code
        super().__init__("provider_error")


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self,*args,**kwargs):
        return None


def fetch_json(path,params):
    if path not in (GET_TOKEN,GET_STORE,GET_ORDER):
        raise ValueError("unsupported_endpoint")
    opener=urllib.request.build_opener(
        urllib.request.ProxyHandler({}),NoRedirect(),
        urllib.request.HTTPSHandler(context=ssl.create_default_context()))
    req=urllib.request.Request(BASE+path+"?"+urllib.parse.urlencode(params),
        headers={"Accept":"application/json","User-Agent":"Pitacco-Production/1.0"},
        method="GET")
    try:
        with opener.open(req,timeout=10) as response:
            if response.status!=200:
                raise ProviderError("http")
            raw=response.read(1048577)
        if len(raw)>1048576:
            raise ProviderError("size")
        result=json.loads(raw,object_pairs_hook=unique_object,
                          parse_constant=invalid_constant)
    except Exception:
        raise ProviderError("transport") from None
    if not isinstance(result,dict) or type(result.get("errno")) is not int:
        raise ProviderError("schema")
    if result["errno"]!=0:
        raise ProviderError(result["errno"])
    if not isinstance(result.get("data"),dict):
        raise ProviderError("schema")
    return result


def token_value(token):
    if not isinstance(token,str) or not 1<=len(token)<=4096 or any(not 33<=ord(c)<=126 for c in token):
        raise ValueError("invalid_token")
    return token


class ProductionReader:
    def __init__(self,read_token,fetch=fetch_json,*,scope=LEGACY_SCOPE):
        self.scope=scope
        self.read_token=read_token
        self.fetch=fetch

    def detail(self,order_id):
        order_id=exact_id(order_id)
        if order_id in (self.scope.app_id,self.scope.shop_id):
            raise ValueError("invalid_order_id")
        return self.fetch(GET_ORDER,{"auth_token":token_value(self.read_token()),"order_id":order_id})

    def store(self):
        d=self.fetch(GET_STORE,{"auth_token":token_value(self.read_token())})["data"]
        if exact_id(d.get("shop_id"))!=self.scope.shop_id or d.get("app_shop_id")!=self.scope.app_shop_id:
            raise ValueError("shop_scope")
        return {k:d.get(k) for k in ("biz_status","sub_biz_status","auto_switch")}
