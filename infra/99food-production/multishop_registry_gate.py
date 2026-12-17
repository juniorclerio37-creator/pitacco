"""Local, fixed-purpose authorization service for the unprivileged receiver.
The public HTTP process never receives a DB transport or provider token.
This module is a release candidate, not installed or enabled by default.
"""
import json, os, socket, socketserver, stat, struct, pathlib
MAX_RESPONSE=1048576
REQUEST=b"registry-v1\n"
SQL="SELECT pitacco_private.marketplace_99food_runtime_registry_v2()"

class GateServer(socketserver.UnixStreamServer):
    def __init__(self,path,query,allowed_uid):
        if type(allowed_uid) is not int or allowed_uid<=0:raise ValueError("receiver_uid_required")
        p=pathlib.Path(path)
        s=p.parent.lstat()
        if not stat.S_ISDIR(s.st_mode) or s.st_uid!=os.geteuid() or stat.S_IMODE(s.st_mode)!=0o750:
            raise ValueError("gate_directory")
        if p.exists() or p.is_symlink():raise ValueError("socket_already_exists")
        self.query=query;self.allowed_uid=allowed_uid
        super().__init__(str(p),Handler)
        try:
            os.chown(p,-1,s.st_gid)
            os.chmod(p,0o660)
        except BaseException:self.server_close();p.unlink();raise
        self.path=p
    def server_close(self):
        super().server_close()
        if hasattr(self,"path"):
            self.path.unlink(missing_ok=True)

class Handler(socketserver.StreamRequestHandler):
    def handle(self):
        try:
            self.request.settimeout(2)
            _,uid,_=struct.unpack("3i",self.request.getsockopt(socket.SOL_SOCKET,socket.SO_PEERCRED,12))
            if uid!=self.server.allowed_uid:return
            if self.rfile.readline(len(REQUEST)+1)!=REQUEST:return
            # No caller-controlled SQL, IDs, filenames or secret access.
            rows=self.server.query(SQL)
            if not isinstance(rows,list):return
            from verify_event import ProductionShopRegistry
            ProductionShopRegistry(rows)
            fields={"store_id","connection_id","app_id","app_shop_id","shop_id","slot","environment","authorized","cutover","actions","logistics"}
            if any(set(r)!=fields for r in rows):return
            raw=json.dumps(rows,separators=(",",":")).encode()
            if len(raw)>MAX_RESPONSE:return
            self.wfile.write(raw+b"\n")
        except Exception:return

def registry(path):
    with socket.socket(socket.AF_UNIX,socket.SOCK_STREAM) as s:
        s.settimeout(3)
        s.connect(str(path))
        s.sendall(REQUEST)
        with s.makefile("rb") as f:raw=f.readline(MAX_RESPONSE+2)
    if not raw.endswith(b"\n") or len(raw)>MAX_RESPONSE+1:raise ValueError("gate_unavailable")
    from verify_event import ProductionShopRegistry,unique_object,invalid_constant
    rows=json.loads(raw,object_pairs_hook=unique_object,parse_constant=invalid_constant)
    if not isinstance(rows,list):raise ValueError("gate_unavailable")
    ProductionShopRegistry(rows)
    return rows

class CurrentRegistryInbox:
    """Match the exact configured account against live authorization before
    accepting a new scoped event. Legacy ingress uses the existing path.
    Revocation does not delete queued evidence. The DB admission gate is
    authoritative again when processing a queued event.
    """
    def __init__(self,legacy,scoped,records,lookup):
        from verify_event import ProductionShopRegistry
        ProductionShopRegistry(records)
        self.legacy=legacy;self.scoped=scoped;self.codec=legacy.codec
        self.records={(r["app_id"],r["app_shop_id"]):r for r in records}
        self.lookup=lookup
    def record(self,raw,signature,secret):
        from verify_event import decode_event,exact_id,APP_ID,APP_SHOP_ID,InvalidEvent
        ev=decode_event(raw)
        identity=(exact_id(ev.get("app_id")),ev.get("app_shop_id"))
        if identity==(APP_ID,APP_SHOP_ID):
            return self.legacy.record(raw,signature,secret)
        r=self.records.get(identity)
        if r is None:raise InvalidEvent("unknown_registry_scope")
        # Signature first, before the privileged local authorization query.
        self.scoped.registry.verify(raw,signature,self.scoped.resolve_secret)
        live=self.lookup()
        if not isinstance(live,list) or live.count(r)!=1:
            raise InvalidEvent("registry_changed")
        return self.scoped.record(raw,signature)

def main():
    import argparse
    p=argparse.ArgumentParser()
    p.add_argument("--socket",required=True);p.add_argument("--receiver-uid",type=int,required=True)
    a=p.parse_args()
    if os.geteuid()!=0 or os.environ.get("PITACCO_99FOOD_MULTISHOP_GATE_ENABLED")!="true":
        raise SystemExit("REGISTRY_GATE_DISABLED")
    from database_adapter import Database
    with GateServer(a.socket,Database().query,a.receiver_uid) as server:
        server.serve_forever(poll_interval=.2)
if __name__=="__main__":main()
