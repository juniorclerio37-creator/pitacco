"""Private-loopback production courier API. No provider actions by default.
The ingress must forward only the exact path over TLS. A server-side
Supabase user lookup AND the SQL delivery/actor binding are required.
"""
import json
import re
import ssl
import urllib.request
import urllib.error

def diagnostic(stage):
    print('99FOOD_COURIER_AUTH '+stage,flush=True)
from own_delivery_plan import valid_uuid
from provider_reader import NoRedirect
from courier_code_adapter import courier_code
from verify_event import unique_object,invalid_constant

PATH="/99food/production/courier"
ORIGINS=frozenset(("https://entregador.pitacco.com.br","https://app.pitacco.com.br"))
# Host-local Supabase Envoy gateway. Keep JWT validation and session RPC,
# but avoid the public Cloudflare round-trip for host-to-host authentication.
AUTH_URL="http://127.0.0.1:8000/auth/v1/user"
SESSION_URL="http://127.0.0.1:8000/rest/v1/rpc/pitacco_courier_session_ready"
AUTH_HOST="api.pitacco.com.br"

def verify_actor(authorization,apikey,opener=None):
    if not isinstance(authorization,str) or not re.fullmatch(r"Bearer [A-Za-z0-9_.-]{20,8192}",authorization):
        diagnostic("BEARER_FORMAT");return None
    if not isinstance(apikey,str) or not re.fullmatch(r"[A-Za-z0-9_.-]{20,4096}",apikey):
        diagnostic("APIKEY_FORMAT");return None
    opener=opener or urllib.request.build_opener(urllib.request.ProxyHandler({}),NoRedirect(),
        urllib.request.HTTPSHandler(context=ssl.create_default_context()))
    request=urllib.request.Request(AUTH_URL,headers={"Authorization":authorization,"apikey":apikey,"Host":AUTH_HOST,
        "Accept":"application/json","Cache-Control":"no-store"},method="GET")
    stage='USER'
    try:
        with opener.open(request,timeout=6) as r:
            if r.status!=200:diagnostic("USER_HTTP_"+str(r.status));return None
            raw=r.read(65537)
        if len(raw)>65536:return None
        user=json.loads(raw,object_pairs_hook=unique_object,parse_constant=invalid_constant)
        actor=user.get("id")
        if not valid_uuid(actor) or user.get("is_anonymous") is True:return None
        # Use the same active, authorized courier-session gate as the existing
        # sandbox endpoint. A valid generic account JWT alone is insufficient.
        check=urllib.request.Request(SESSION_URL,
            data=b"{}",headers={"Authorization":authorization,"apikey":apikey,"Host":AUTH_HOST,
            "Accept":"application/json","Content-Type":"application/json","Cache-Control":"no-store"},method="POST")
        stage="SESSION"
        with opener.open(check,timeout=6) as r:
            if r.status!=200 or r.read(32).strip()!=b"true":diagnostic("SESSION_NOT_READY");return None
        diagnostic("OK");return actor
    except urllib.error.HTTPError as exc:
        diagnostic(stage+"_HTTP_"+str(exc.code));return None
    except Exception:
        diagnostic(stage+"_UNAVAILABLE");return None

def handle(raw,authorization,apikey,db,reader,writer,*,enabled=False,auth=verify_actor):
    if enabled is not True:return 503,{"status":"disabled"}
    if not isinstance(raw,bytes) or not 1<=len(raw)<=512:return 400,{"status":"invalid_request"}
    try:
        data=json.loads(raw,object_pairs_hook=unique_object,parse_constant=invalid_constant)
        if not isinstance(data,dict) or not valid_uuid(data.get("delivery_id")):raise ValueError()
        if set(data)=={"delivery_id","operation"} and data["operation"]=="status":
            code=None
        elif set(data)=={"delivery_id","code"} and isinstance(data["code"],str) and re.fullmatch(r"[0-9]{4}",data["code"]):
            code=data["code"]
        else:raise ValueError()
    except Exception:return 400,{"status":"invalid_request"}
    actor=auth(authorization,apikey)
    if not valid_uuid(actor):return 401,{"status":"denied"}
    try:
        result=courier_code(data["delivery_id"],actor,db,reader,writer,enabled=True,code=code)
        status=result.get("status")
        if status=="blocked":return 403,{"status":"denied"}
        if status in ("ready","confirmed","invalid_code","disabled","not_sent"):
            return 200,{"status":status}
        return 200,{"status":"reconciliation_required"}
    except Exception:
        return 200,{"status":"reconciliation_required"}
