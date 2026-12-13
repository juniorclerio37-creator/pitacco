#!/usr/bin/env python3
"""Cache the current production token encrypted on this VPS; never refresh it."""
import datetime
import fcntl
import os
from pathlib import Path
import stat
import subprocess
import tempfile
import time
import hmac

from provider_reader import fetch_json, GET_TOKEN, GET_STORE, token_value, ProviderError
from verify_event import APP_ID, APP_SHOP_ID, SHOP_ID, exact_id

ROOT=Path("/etc/pitacco/99food-production")
APP_NAME="pitacco-99food-production-app-secret"
TOKEN_NAME="pitacco-99food-production-auth-token"

def check_private(path, mode, directory=False):
    s=path.lstat()
    if s.st_uid!=0 or stat.S_IMODE(s.st_mode)!=mode or not (stat.S_ISDIR(s.st_mode) if directory else stat.S_ISREG(s.st_mode)):
        raise ValueError("private_path_required")

def decrypt(path,name):
    check_private(path,0o600)
    return subprocess.run(["systemd-creds","decrypt","--name="+name,str(path),"-"],
                          stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,
                          timeout=10,check=True).stdout

def main():
    if os.geteuid()!=0: raise ValueError("root_required")
    os.umask(0o077)
    check_private(ROOT,0o700,True)
    with (ROOT/".enrollment.lock").open("a") as lock:
        fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        secret=decrypt(ROOT/"app-secret.cred",APP_NAME).decode("ascii")
        if not 16<=len(secret)<=512 or any(not 33<=ord(c)<=126 for c in secret):
            raise ValueError("invalid_secret")
        gate=ROOT/"last-auth-get"
        if gate.exists():
            check_private(gate,0o600)
            if time.time()-float(gate.read_text())<30: raise ValueError("cooldown")
        gate.write_text(str(time.time()))
        gate.chmod(0o600)
        response=fetch_json(GET_TOKEN,{"app_id":APP_ID,"app_secret":secret,"app_shop_id":APP_SHOP_ID})["data"]
        del secret
        if exact_id(response.get("app_id"))!=APP_ID or response.get("app_shop_id")!=APP_SHOP_ID:
            raise ValueError("app_scope")
        token=token_value(response.get("auth_token"))
        expiry=response.get("token_expiration_time")
        if type(expiry) is not int or expiry<=time.time()+30:
            raise ValueError("expired_token")
        store=fetch_json(GET_STORE,{"auth_token":token})["data"]
        if exact_id(store.get("shop_id"))!=SHOP_ID or store.get("app_shop_id")!=APP_SHOP_ID:
            raise ValueError("shop_scope")
        # Cache both token and expiry atomically under authenticated encryption.
        import json
        raw=json.dumps({"app_id":APP_ID,"shop_id":SHOP_ID,"app_shop_id":APP_SHOP_ID,
                        "token":token,"expiry":expiry},separators=(",",":")).encode()
        with tempfile.TemporaryDirectory(prefix=".token-",dir=ROOT) as tmp:
            p=Path(tmp)/"token.cred"
            subprocess.run(["systemd-creds","encrypt","--with-key=host","--name="+TOKEN_NAME,"-",str(p)],
                           input=raw,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,timeout=10,check=True)
            p.chmod(0o600)
            if not hmac.compare_digest(raw,decrypt(p,TOKEN_NAME)):
                raise ValueError("encryption_roundtrip")
            target=ROOT/"auth-token.cred"
            if target.exists() or target.is_symlink():
                check_private(target,0o600)
            with p.open("rb") as f: os.fsync(f.fileno())
            os.replace(p,target)
            fd=os.open(ROOT,os.O_RDONLY|os.O_DIRECTORY)
            try: os.fsync(fd)
            finally: os.close(fd)
        print("TOKEN_PRODUCAO_CACHE_CRIPTOGRAFADO_OK")
        print("TOKEN_VALIDADE_UTC="+datetime.datetime.fromtimestamp(expiry,datetime.timezone.utc).isoformat())
        print("NENHUM_REFRESH_EXECUTADO")

if __name__=="__main__":
    try:
        main()
    except ProviderError as e:
        print("PROVIDER_ERRNO="+str(e.code) if type(e.code) is int else "PROVIDER_CONSULTA_FALHOU")
        raise SystemExit(1) from None
    except Exception:
        raise SystemExit("CACHE_PRODUCAO_NAO_CONFIRMADO") from None
