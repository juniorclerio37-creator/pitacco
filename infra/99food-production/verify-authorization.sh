#!/usr/bin/env bash
# Read-only provider validation: never print URLs, credentials or raw responses.
set +x
set -euo pipefail
umask 077
[[ $(id -u) == 0 ]]
DIR=/etc/pitacco/99food-production
[[ ! -L "$DIR" && $(stat -c '%u:%a' "$DIR") == 0:700 ]]
[[ -f "$DIR/app-secret.cred" && ! -L "$DIR/app-secret.cred" && $(stat -c '%u:%a' "$DIR/app-secret.cred") == 0:600 ]]
exec 9>"$DIR/.enrollment.lock"
flock -n 9
python3 - <<'PY'
import datetime, json, subprocess, ssl, time, urllib.parse, urllib.request, urllib.error, sys
from pathlib import Path
APP="5764607618813790295"
SHOP="5764608224175853542"
LOCAL="8732707e-e0e4-47af-b930-3e7d2d9042b9"
BASE="https://openapi.99food.com"
class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self,*args,**kwargs): return None
opener=urllib.request.build_opener(urllib.request.ProxyHandler({}),NoRedirect(),urllib.request.HTTPSHandler(context=ssl.create_default_context()))
def get(path,params):
    if path not in ("/v1/auth/authtoken/get","/v1/shop/shop/detail"): raise ValueError("PATH")
    request=urllib.request.Request(BASE+path+"?"+urllib.parse.urlencode(params),headers={"Accept":"application/json","User-Agent":"Pitacco-Production/1.0"},method="GET")
    try:
        with opener.open(request,timeout=12) as response:
            if response.status!=200: raise ValueError("HTTP")
            raw=response.read(1048577)
        if len(raw)>1048576: raise ValueError("SIZE")
        def unique(pairs):
            result={}
            for k,v in pairs:
                if k in result: raise ValueError("DUPLICATE")
                result[k]=v
            return result
        d=json.loads(raw,object_pairs_hook=unique)
        errno=d.get("errno")
        if type(errno) is not int: raise ValueError("ERRNO")
        if errno!=0:
            print("API_ERRNO="+str(errno))
            sys.exit(2)
        if not isinstance(d.get("data"),dict): raise ValueError("DATA")
        return d["data"]
    except urllib.error.HTTPError as e:
        print("API_HTTP="+str(e.code))
        sys.exit(2)
    except Exception:
        sys.exit("RESPOSTA_API_NAO_VALIDADA")
def exact(value,expected):
    return type(value) in (int,str) and str(value)==expected
try:
    s=subprocess.run(["systemd-creds","decrypt","--name=pitacco-99food-production-app-secret","/etc/pitacco/99food-production/app-secret.cred","-"],stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,check=True,timeout=10).stdout.decode("ascii")
    if not 16<=len(s)<=512 or any(not 33<=ord(c)<=126 for c in s): raise ValueError("SECRET")
    # GET cooldown, persisted before call, including failed/ambiguous requests.
    gate=Path("/etc/pitacco/99food-production/last-auth-get")
    if gate.exists() and time.time()-float(gate.read_text())<30:
        sys.exit("COOLDOWN_AUTH_GET_30S")
    gate.write_text(str(time.time()))
    gate.chmod(0o600)
    d=get("/v1/auth/authtoken/get",{"app_id":APP,"app_secret":s,"app_shop_id":LOCAL})
    del s
    if not exact(d.get("app_id"),APP) or d.get("app_shop_id")!=LOCAL: raise ValueError("APP_SCOPE")
    token=d.get("auth_token")
    expiry=int(d["token_expiration_time"])
    if not isinstance(token,str) or not token or len(token)>4096 or expiry<=time.time()+30: raise ValueError("TOKEN")
    detail=get("/v1/shop/shop/detail",{"auth_token":token})
    del token
    if not exact(detail.get("shop_id"),SHOP) or detail.get("app_shop_id")!=LOCAL: raise ValueError("SHOP_SCOPE")
    print("APP_ID="+APP)
    print("SHOP_ID="+SHOP)
    print("APP_SHOP_ID="+LOCAL)
    print("TOKEN_VALIDADE_UTC="+datetime.datetime.fromtimestamp(expiry,datetime.timezone.utc).isoformat())
    for k in ("biz_status","sub_biz_status","auto_switch"):
        v=detail.get(k)
        if type(v) is int and 0<=v<=20: print(k.upper()+"="+str(v))
    print("AUTENTICACAO_PRODUCAO_VALIDADA")
    print("NENHUMA_ALTERACAO_NA_99FOOD")
except Exception:
    sys.exit("VALIDACAO_PRODUCAO_NAO_CONFIRMADA")
PY
