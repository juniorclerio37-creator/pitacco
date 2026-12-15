"""Host credential renewal adapter. Explicit opt-in, never run from public HTTP.
Uses the same enrollment lock and encrypted cache as the current token reader.
Only expiration/timing metadata is persisted outside systemd encrypted credentials.
"""
import contextlib
import fcntl
import hashlib
import hmac
import json
import os
import ssl
import subprocess
import tempfile
import time
import urllib.parse
import urllib.request
from pathlib import Path
from cache_current_token import ROOT,APP_NAME,TOKEN_NAME,check_private,decrypt
from provider_reader import BASE,GET_STORE,fetch_json,NoRedirect,token_value
from verify_event import exact_id,unique_object,invalid_constant
from shop_scope import LEGACY_SCOPE
from token_reader import credential_location
from token_renewal import renew

def sync_dir(root):
    fd=os.open(root,os.O_RDONLY|os.O_DIRECTORY)
    try:os.fsync(fd)
    finally:os.close(fd)

def atomic_write(path,raw):
    with tempfile.NamedTemporaryFile(dir=path.parent,prefix=".renewal-",delete=False) as f:
        p=Path(f.name)
        try:
            os.fchmod(f.fileno(),0o600)
            f.write(raw);f.flush();os.fsync(f.fileno())
            os.replace(p,path);sync_dir(path.parent)
        finally:
            if p.exists():p.unlink()

def checked_json(path):
    check_private(path,0o600)
    return json.loads(path.read_bytes(),object_pairs_hook=unique_object,parse_constant=invalid_constant)

@contextlib.contextmanager
def token_lock(root=ROOT,*,exclusive=False):
    check_private(root,0o700,True)
    fd=os.open(root/".enrollment.lock",os.O_CREAT|os.O_RDWR|os.O_NOFOLLOW,0o600)
    with os.fdopen(fd,"r+") as f:
        check_private(root/".enrollment.lock",0o600)
        try:fcntl.flock(f, (fcntl.LOCK_EX if exclusive else fcntl.LOCK_SH)|fcntl.LOCK_NB)
        except BlockingIOError:
            yield False
            return
        yield True

@contextlib.contextmanager
def mutation_token(root=None,*,scope=LEGACY_SCOPE):
    from token_reader import read_token
    expected,name=credential_location(scope)
    if root is None:root=expected
    if scope!=LEGACY_SCOPE:
        if root!=expected:raise ValueError("credential_binding_required")
        check_private(ROOT,0o700,True)
        check_private(ROOT/"accounts",0o700,True)
    with token_lock(root) as acquired:
        if not acquired or (root/"refresh-intent.json").exists() or (root/"refresh-intent.json").is_symlink():
            raise ValueError("token_renewal_pending")
        yield read_token(scope=scope,load=lambda:decrypt(root/"auth-token.cred",name))

class HostRenewal:
    def __init__(self,root=None,clock=time.time,*,scope=LEGACY_SCOPE):
        expected,token_name=credential_location(scope)
        if root is None:root=expected
        if scope!=LEGACY_SCOPE and root!=expected:raise ValueError("credential_binding_required")
        self.scope=scope;self.token_name=token_name
        self.app_name=APP_NAME if scope==LEGACY_SCOPE else APP_NAME+"-"+scope.connection_id
        self.root=root;self.clock=clock;self.intent=root/"refresh-intent.json"
        self.opener=urllib.request.build_opener(urllib.request.ProxyHandler({}),NoRedirect(),
            urllib.request.HTTPSHandler(context=ssl.create_default_context()))
    def lease(self):
        if self.scope!=LEGACY_SCOPE:
            check_private(ROOT,0o700,True)
            check_private(ROOT/"accounts",0o700,True)
        return token_lock(self.root,exclusive=True)
    def inspect(self):
        raw=decrypt(self.root/"auth-token.cred",self.token_name)
        d=json.loads(raw,object_pairs_hook=unique_object,parse_constant=invalid_constant)
        if (d.get("app_id"),d.get("app_shop_id"),d.get("shop_id"))!=self.scope.provider_identity:
            raise ValueError("scope")
        token_value(d["token"])
        if type(d.get("expiry")) is not int:raise ValueError("expiry")
        return {"expiry":d["expiry"]}
    def pending(self):
        if not self.intent.exists() and not self.intent.is_symlink():return None
        d=checked_json(self.intent)
        if set(d)!={"expiry","started"}:raise ValueError("intent")
        return d
    def reserve_get(self,now,interval):
        p=self.root/"last-auth-get"
        if p.exists() or p.is_symlink():
            check_private(p,0o600)
            previous=float(p.read_text())
            if not 0<=previous<=now or now-previous<interval:return False
        atomic_write(p,str(now).encode());return True
    def reserve_refresh(self,expiry,now):
        if self.pending() is not None:return False
        atomic_write(self.intent,json.dumps({"expiry":expiry,"started":now},separators=(",",":")).encode())
        return True
    def auth(self,action):
        if action not in ("get","refresh"):raise ValueError("auth_action")
        secret=decrypt(self.root/"app-secret.cred",self.app_name).decode("ascii")
        if not 16<=len(secret)<=512 or any(not 33<=ord(c)<=126 for c in secret):raise ValueError("secret")
        params={"app_id":self.scope.app_id,"app_secret":secret,"app_shop_id":self.scope.app_shop_id,"timestamp":str(int(self.clock()))}
        params["sign"]=hashlib.md5(("&".join(k+"="+params[k] for k in sorted(params))+secret).encode()).hexdigest()
        url=BASE+"/v1/auth/authtoken/"+action+"?"+urllib.parse.urlencode(params)
        req=urllib.request.Request(url,headers={"Accept":"application/json","Cache-Control":"no-store"},method="GET")
        try:
            with self.opener.open(req,timeout=8) as r:
                if r.status!=200:raise ValueError("auth_http")
                raw=r.read(1048577)
            if len(raw)>1048576:raise ValueError("auth_size")
            result=json.loads(raw,object_pairs_hook=unique_object,parse_constant=invalid_constant)
            if not isinstance(result,dict) or type(result.get("errno")) is not int:raise ValueError("auth_schema")
            return result
        except Exception:raise RuntimeError("auth_unconfirmed") from None
    def get(self):return self.auth("get")
    def refresh(self):
        if self.pending() is None:raise ValueError("intent_required")
        return self.auth("refresh")
    def verify_shop(self,token):
        d=fetch_json(GET_STORE,{"auth_token":token})["data"]
        if d.get("app_shop_id")!=self.scope.app_shop_id:raise ValueError("shop_scope")
        return exact_id(d["shop_id"])
    def commit(self,token,expiry,intent):
        if self.pending()!=intent or expiry<self.inspect()["expiry"]:return False
        raw=json.dumps({"app_id":self.scope.app_id,"shop_id":self.scope.shop_id,"app_shop_id":self.scope.app_shop_id,
                        "token":token_value(token),"expiry":expiry},separators=(",",":")).encode()
        with tempfile.TemporaryDirectory(prefix=".renewed-",dir=self.root) as tmp:
            p=Path(tmp)/"token.cred"
            subprocess.run(["systemd-creds","encrypt","--with-key=host","--name="+self.token_name,"-",str(p)],
                input=raw,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,timeout=10,check=True)
            p.chmod(0o600)
            if not hmac.compare_digest(raw,decrypt(p,self.token_name)):raise ValueError("roundtrip")
            with p.open("rb") as f:os.fsync(f.fileno())
            check_private(self.root/"auth-token.cred",0o600)
            os.replace(p,self.root/"auth-token.cred");sync_dir(self.root)
        if intent is not None:
            self.intent.unlink();sync_dir(self.root)
        return True

def main():
    if os.geteuid()!=0:raise ValueError("root_required")
    os.umask(0o077)
    enabled=os.environ.get("PITACCO_99FOOD_PRODUCTION_RENEWAL_ENABLED")=="true"
    result=renew(HostRenewal(),enabled=enabled)
    print("99FOOD_TOKEN_"+result["status"].upper(),flush=True)
    if result["status"]=="review":raise SystemExit(1)
if __name__=="__main__":
    try:main()
    except Exception:raise SystemExit("99FOOD_TOKEN_RENEWAL_BLOCKED") from None
