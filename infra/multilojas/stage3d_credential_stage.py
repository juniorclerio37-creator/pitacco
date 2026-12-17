#!/usr/bin/env python3
"""Stage account-specific encrypted credentials; no activation or network calls
outside the supplied official read-only verifier. This module is not a service.
The caller must independently obtain and bind provider evidence to the reserved
connection; never call it with webhook-selected identity. No overwrite.
"""
import hashlib, hmac, json, os, pathlib, re, secrets, stat, subprocess, tempfile, time, uuid, fcntl
from dataclasses import dataclass

@dataclass(frozen=True)
class Account:
    store_id: str
    connection_id: str
    app_id: str
    app_shop_id: str
    shop_id: str
    def __post_init__(self):
        for x in (self.store_id,self.connection_id):
            if str(uuid.UUID(x))!=x: raise ValueError("uuid")
        for x in (self.app_id,self.shop_id):
            if not re.fullmatch(r"[1-9][0-9]{0,18}",x) or int(x)>9223372036854775807:
                raise ValueError("provider_id")
        if not isinstance(self.app_shop_id,str) or not 1<=len(self.app_shop_id)<=200 or self.app_shop_id.strip()!=self.app_shop_id or any(ord(c)<32 for c in self.app_shop_id):
            raise ValueError("app_shop")
        if (self.app_id,self.app_shop_id,self.shop_id)==("5764607618813790295","8732707e-e0e4-47af-b930-3e7d2d9042b9","5764608224175853542"):
            raise ValueError("legacy_cutover_required")
    def names(self):
        return {f:"pitacco-99food-production-"+n+"-"+self.connection_id for f,n in
                (("app-secret.cred","app-secret"),("auth-token.cred","auth-token"),("inbox-key.cred","inbox-key"))}

def private(path,mode,dir=False):
    s=path.lstat()
    if s.st_uid!=os.geteuid() or stat.S_IMODE(s.st_mode)!=mode or not (stat.S_ISDIR(s.st_mode) if dir else stat.S_ISREG(s.st_mode)):
        raise ValueError("private_path")

def sync(path):
    fd=os.open(path,os.O_RDONLY|os.O_NOFOLLOW)
    try:os.fsync(fd)
    finally:os.close(fd)

def crypt(path,name,raw):
    subprocess.run(["systemd-creds","encrypt","--with-key=host","--name="+name,"-",str(path)],input=raw,
                   stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,check=True,timeout=20)
    path.chmod(0o600)
    if not hmac.compare_digest(raw,decrypt(path,name)):raise ValueError("credential_roundtrip")
    sync(path)

def decrypt(path,name):
    private(path,0o600)
    return subprocess.run(["systemd-creds","decrypt","--name="+name,str(path),"-"],stdout=subprocess.PIPE,
                          stderr=subprocess.DEVNULL,check=True,timeout=20).stdout

def stage(root,account,secret,token,expiry,verify_shop,*,clock=time.time):
    if os.geteuid()!=0:raise ValueError("root_required")
    root=pathlib.Path(root);private(root,0o700,True)
    if type(secret) is not bytes or not 16<=len(secret)<=512 or any(not 33<=c<=126 for c in secret):raise ValueError("secret")
    if not isinstance(token,str) or not 16<=len(token)<=4096 or any(not 33<=ord(c)<=126 for c in token):raise ValueError("token")
    if type(expiry) is not int or expiry<=clock()+30:raise ValueError("expiry")
    # Read-only shop detail: exact identity or fail closed. No fallback.
    observed=verify_shop(token)
    if not isinstance(observed,dict) or observed.get("shop_id")!=account.shop_id or observed.get("app_shop_id")!=account.app_shop_id:
        raise ValueError("provider_scope")
    target=root/account.connection_id
    names=account.names()
    fd=os.open(root/".stage.lock",os.O_CREAT|os.O_RDWR|os.O_NOFOLLOW,0o600)
    with os.fdopen(fd,"rb") as lock:
        private(root/".stage.lock",0o600);fcntl.flock(lock,fcntl.LOCK_EX)
        if target.exists() or target.is_symlink():
            # An existing directory may contain a newer token or queued
            # events. Never overwrite, regenerate its key, or repair blindly.
            raise FileExistsError("already_staged")
        raw=json.dumps({"app_id":account.app_id,"app_shop_id":account.app_shop_id,
            "shop_id":account.shop_id,"token":token,"expiry":expiry},separators=(",",":")).encode()
        with tempfile.TemporaryDirectory(prefix=".stage-",dir=root) as tmp:
            p=pathlib.Path(tmp)/"account";p.mkdir(mode=0o700)
            for name,value in (("app-secret.cred",secret),("auth-token.cred",raw),("inbox-key.cred",secrets.token_bytes(32))):
                crypt(p/name,names[name],value)
            sync(p);os.rename(p,target);sync(root)
    return {"status":"staged","connection_id":account.connection_id,"activated":False}

def selftest():
    os.umask(0o077)
    with tempfile.TemporaryDirectory(prefix="pitacco-held-credentials-") as tmp:
        root=pathlib.Path(tmp);private(root,0o700,True)
        store=str(uuid.uuid4());keys=set();names=set();tokens=[]
        for i in range(1,4):
            a=Account(store,str(uuid.uuid4()),"9000000000000080000","synthetic-"+str(i),str(9000000000000090000+i))
            secret=("synthetic-secret-"+str(i)).encode();token="synthetic-token-"+str(i)+"-offline"
            expiry=int(time.time())+3600
            verifier=lambda t: {"shop_id":a.shop_id,"app_shop_id":a.app_shop_id} if t==token else {}
            try:stage(root,a,secret,token,expiry,lambda t:{"shop_id":"1","app_shop_id":a.app_shop_id})
            except ValueError as e:assert str(e)=="provider_scope"
            else:raise AssertionError("wrong_shop_accepted")
            assert not (root/a.connection_id).exists()
            assert stage(root,a,secret,token,expiry,verifier)["activated"] is False
            d=root/a.connection_id;private(d,0o700,True)
            n=a.names();assert decrypt(d/"app-secret.cred",n["app-secret.cred"])==secret
            key=decrypt(d/"inbox-key.cred",n["inbox-key.cred"]);assert len(key)==32;keys.add(key)
            raw=decrypt(d/"auth-token.cred",n["auth-token.cred"])
            assert json.loads(raw)=={"app_id":a.app_id,"app_shop_id":a.app_shop_id,"shop_id":a.shop_id,"token":token,"expiry":expiry}
            for file in n:
                private(d/file,0o600);assert secret not in (d/file).read_bytes() and token.encode() not in (d/file).read_bytes()
            before={f:hashlib.sha256((d/f).read_bytes()).digest() for f in n}
            try:stage(root,a,secret,token,expiry,verifier)
            except FileExistsError:pass
            else:raise AssertionError("overwrite")
            assert before=={f:hashlib.sha256((d/f).read_bytes()).digest() for f in n}
            names.update(n.values());tokens.append((d,n))
            print("CONTA_"+str(i)+"_COFRE_CRIPTOGRAFADO_SEM_SOBRESCRITA_OK",flush=True)
        assert len(keys)==3 and len(names)==9
        try:decrypt(tokens[0][0]/"auth-token.cred",tokens[1][1]["auth-token.cred"])
        except subprocess.CalledProcessError:pass
        else:raise AssertionError("credential_name_cross_scope")
    print("COFRES_3_CONTAS_ISOLADOS_OK")
if __name__=="__main__":
    import sys
    if sys.argv[1:]!=["--selftest"]:raise SystemExit("ONLY_OFFLINE_SELFTEST_AVAILABLE")
    selftest()
