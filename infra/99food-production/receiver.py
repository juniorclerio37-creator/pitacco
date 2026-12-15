"""Loopback-only production webhook receiver. Not installed or enabled by default.

The operator must independently validate encrypted event storage, relay and
fallback before enabling ACKs. No Docker access or order mutations here.
"""
import hmac
import json
import re
import socket
import threading
from http.server import BaseHTTPRequestHandler, HTTPServer
from socketserver import ThreadingMixIn
from verify_event import MAX_BODY, InvalidEvent, verify

PATH="/99food/production"
class Receiver(ThreadingMixIn,HTTPServer):
    daemon_threads=True
    request_queue_size=16
    def __init__(self,addr,inbox,secret,relay_key,*,enabled=False,signed_public=False,cutover=None):
        if addr[0]!="127.0.0.1":raise ValueError("loopback_required")
        if not isinstance(relay_key,str) or not re.fullmatch("[a-f0-9]{64}",relay_key):raise ValueError("relay_key_required")
        self.inbox=inbox;self.secret=secret;self.relay_key=relay_key
        if enabled is True and getattr(inbox,'codec',None) is None:raise ValueError('encrypted_inbox_required')
        if cutover is not None and (type(cutover) is not int or cutover<=0):raise ValueError('invalid_cutover')
        self.cutover=cutover
        self.enabled=enabled is True
        self.signed_public=signed_public is True
        self.slots=threading.BoundedSemaphore(8)
        super().__init__(addr,Handler)
    def process_request(self,request,address):
        if not self.slots.acquire(blocking=False):
            self.shutdown_request(request)
            return
        try:super().process_request(request,address)
        except BaseException:
            self.slots.release()
            raise
    def process_request_thread(self,*args):
        try:super().process_request_thread(*args)
        finally:self.slots.release()
    def handle_error(self,request,address):
        pass

class Handler(BaseHTTPRequestHandler):
    protocol_version="HTTP/1.0"
    def setup(self):
        self.request.settimeout(2)
        super().setup()
    def log_message(self,*args):pass
    def reply(self,status,errno,message):
        body=json.dumps({"errno":errno,"errmsg":message},separators=(",",":")).encode()
        self.send_response(status)
        self.send_header("Content-Type","application/json")
        self.send_header("Content-Length",str(len(body)))
        self.send_header("Cache-Control","no-store")
        self.send_header("Connection","close")
        self.end_headers()
        self.wfile.write(body)
        self.close_connection=True
    def single(self,name):
        values=self.headers.get_all(name,[])
        return values[0] if len(values)==1 else None
    def do_GET(self):
        self.reply(404,1,"not found")
    def do_POST(self):
        if self.path!=PATH:
            return self.reply(404,1,"not found")
        key=self.single("X-Pitacco-Production-Relay")
        local_relay=isinstance(key,str) and hmac.compare_digest(key,self.server.relay_key)
        # The dedicated HTTPS tunnel route may carry native provider callbacks
        # without an extra shared relay secret. Their original signature is
        # mandatory and checked over the exact bytes before any persistence.
        if not local_relay and not self.server.signed_public:
            return self.reply(403,1,"forbidden")
        if not self.server.enabled or getattr(self.server.inbox,'codec',None) is None:
            return self.reply(503,1,"disabled")
        if self.headers.get_all("Transfer-Encoding") or self.headers.get_all("Content-Encoding"):
            return self.reply(400,1,"invalid encoding")
        length=self.single("Content-Length")
        signature=self.single("didi-header-sign")
        if not isinstance(length,str) or not re.fullmatch("[1-9][0-9]{0,6}",length) or int(length)>MAX_BODY:
            return self.reply(400,1,"invalid length")
        if not isinstance(signature,str) or not re.fullmatch("[a-fA-F0-9]{32}",signature):
            return self.reply(403,1,"invalid signature")
        try:
            raw=self.rfile.read(int(length))
            if len(raw)!=int(length):return self.reply(400,1,"incomplete")
            if self.server.cutover is not None:
                from verify_event import decode_event,exact_id,APP_ID,APP_SHOP_ID
                candidate=decode_event(raw)
                # Scoped ingress enforces its own per-account cutover before
                # persistence. The legacy cutover must not reject other shops.
                meta=(verify(raw,signature,self.server.secret)
                      if not getattr(self.server.inbox,'scoped',None) or
                      (exact_id(candidate.get('app_id'))==APP_ID and candidate.get('app_shop_id')==APP_SHOP_ID)
                      else None)
                if meta is not None and meta["timestamp"]<self.server.cutover:
                    return self.reply(409,1,"before cutover")
            evidence=self.server.inbox.record(raw,signature,self.server.secret)
            if evidence.get("recorded") is not True:raise RuntimeError("not durable")
        except InvalidEvent:
            return self.reply(403,1,"invalid event")
        except (OSError,RuntimeError,ValueError):
            return self.reply(503,1,"unavailable")
        except Exception:
            return self.reply(503,1,"unavailable")
        return self.reply(200,0,"ok")
