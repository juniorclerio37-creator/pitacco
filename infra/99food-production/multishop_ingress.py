"""Private dynamic ingress broker. No provider mutation, SQL writes or secret export.

Only the local receiver UID may submit a bounded signed event. The public HTTP
process retains the legacy queue and never obtains new account credentials.
"""
import argparse
import os
import re
import socket
import socketserver
import stat
import struct
from pathlib import Path
from verify_event import (MAX_BODY, InvalidEvent, ProductionShopRegistry,
                          decode_event, exact_id, APP_ID, APP_SHOP_ID)
from inbox import InboxUnavailable
from multishop_inbox import MultiShopInboxRouter

SOCKET=Path("/run/pitacco-99food-multishop/ingress.sock")
SIGNATURE=re.compile(r"[a-fA-F0-9]{32}")
OK=b"OK\n"
INVALID=b"INVALID\n"
UNAVAILABLE=b"UNAVAILABLE\n"

class ScopedIngress:
    def __init__(self,manifest,db,secret,queue):
        self.manifest=manifest;self.db=db;self.secret=secret;self.queue=queue
    def record(self,raw,signature):
        from multishop_runtime import validate_records,verified_accounts
        if not isinstance(raw,bytes) or not 0<len(raw)<=MAX_BODY or not isinstance(signature,str) or not SIGNATURE.fullmatch(signature):
            raise InvalidEvent("invalid_request")
        event=decode_event(raw)
        identity=(exact_id(event.get("app_id")),event.get("app_shop_id"))
        if identity==(APP_ID,APP_SHOP_ID):
            raise InvalidEvent("legacy_route_required")
        manifest=self.manifest()
        if manifest.get("enabled") is not True:
            raise InboxUnavailable("scoped_ingress_disabled")
        configured=validate_records(manifest["accounts"])
        selected=[(scope,r) for scope,r in configured.values()
                  if scope.provider_identity[:2]==identity]
        if not selected:
            # The account may have just been authorized, before the next sync.
            # Do not acknowledge or permanently discard that callback.
            raise InboxUnavailable("scope_not_synchronized")
        scope,row=selected[0]
        secret=self.secret(scope)
        registry=ProductionShopRegistry([row])
        meta=registry.verify(raw,signature,lambda _:secret)
        if meta["timestamp"]<row["cutover"]:
            raise InvalidEvent("before_cutover")
        # A valid signature is necessary but not sufficient: consult live SQL
        # only after authentication. Changed/revoked scopes never reroute.
        if verified_accounts(manifest,self.db).get(scope.connection_id)!=(scope,row):
            raise InvalidEvent("registry_changed")
        if self.manifest()!=manifest:
            raise InboxUnavailable("manifest_changed")
        router=MultiShopInboxRouter([row],{scope.connection_id:self.queue(scope)},lambda _:secret)
        return router.record(raw,signature)

class IngressServer(socketserver.UnixStreamServer):
    request_queue_size=8
    def __init__(self,path,router,allowed_uid):
        if type(allowed_uid) is not int or allowed_uid<0:
            raise ValueError("receiver_uid")
        p=Path(path);s=p.parent.lstat()
        if not stat.S_ISDIR(s.st_mode) or s.st_uid!=os.geteuid() or stat.S_IMODE(s.st_mode)!=0o750:
            raise ValueError("socket_directory")
        if p.exists() or p.is_symlink():
            raise ValueError("socket_exists")
        self.router=router;self.allowed_uid=allowed_uid
        super().__init__(str(p),IngressHandler)
        self.path=p
        try:
            os.chown(p,-1,s.st_gid);os.chmod(p,0o660)
        except BaseException:
            self.server_close();raise
    def server_close(self):
        super().server_close()
        if hasattr(self,"path"):
            self.path.unlink(missing_ok=True)

class IngressHandler(socketserver.StreamRequestHandler):
    def handle(self):
        try:
            self.request.settimeout(2)
            _,uid,_=struct.unpack("3i",self.request.getsockopt(socket.SOL_SOCKET,socket.SO_PEERCRED,12))
            if uid!=self.server.allowed_uid:return
            header=self.rfile.read(4)
            if len(header)!=4:return
            length=struct.unpack("!I",header)[0]
            if not 0<length<=MAX_BODY:return
            signature=self.rfile.read(32).decode("ascii")
            if not SIGNATURE.fullmatch(signature):return
            raw=self.rfile.read(length)
            if len(raw)!=length:return
            result=self.server.router.record(raw,signature)
            status=OK if result.get("recorded") is True else UNAVAILABLE
        except InvalidEvent:
            status=INVALID
        except Exception:
            status=UNAVAILABLE
        try:self.wfile.write(status)
        except OSError:pass

class IngressClient:
    def __init__(self,path=SOCKET):
        self.path=path
    def record(self,raw,signature):
        if not isinstance(raw,bytes) or not 0<len(raw)<=MAX_BODY or not isinstance(signature,str) or not SIGNATURE.fullmatch(signature):
            raise InvalidEvent("invalid_request")
        with socket.socket(socket.AF_UNIX,socket.SOCK_STREAM) as sock:
            sock.settimeout(20)
            sock.connect(str(self.path))
            sock.sendall(struct.pack("!I",len(raw))+signature.encode("ascii")+raw)
            with sock.makefile("rb") as response:
                status=response.readline(32)
        if status==INVALID:raise InvalidEvent("scoped_event_invalid")
        if status!=OK:raise InboxUnavailable("scoped_persistence_unconfirmed")
        return {"recorded":True}

def main():
    p=argparse.ArgumentParser()
    p.add_argument("--receiver-uid",type=int,required=True)
    a=p.parse_args()
    if os.geteuid()!=0 or os.environ.get("PITACCO_99FOOD_MULTISHOP_INGRESS_ENABLED")!="true":
        raise SystemExit("MULTISHOP_INGRESS_DISABLED")
    os.umask(0o077)
    from database_adapter import Database
    from multishop_runtime import load_manifest,scoped_secret,scoped_codec,INBOX
    from inbox import Inbox
    from cache_current_token import check_private
    check_private(INBOX,0o700,True)
    router=ScopedIngress(load_manifest,Database(),scoped_secret,
                         lambda scope:Inbox(INBOX,scope=scope,codec=scoped_codec(scope)))
    with IngressServer(SOCKET,router,a.receiver_uid) as server:
        server.serve_forever(poll_interval=.2)
if __name__=="__main__":
    try:main()
    except Exception:raise SystemExit("MULTISHOP_INGRESS_BLOCKED") from None
