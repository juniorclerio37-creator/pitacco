#!/usr/bin/env python3
"""Loopback-only courier endpoint. Separate service from webhook receiver.
Do not expose directly: require the dedicated HTTPS reverse-proxy path.
"""
import json
import os
import socket
from http.server import BaseHTTPRequestHandler,HTTPServer
from courier_api import PATH,ORIGINS,handle
from database_adapter import Database
from provider_reader import ProductionReader
from provider_writer import ProductionWriter
from token_renewal_host import mutation_token
from multishop_courier_host import route_courier

class Handler(BaseHTTPRequestHandler):
    server_version="Pitacco"
    sys_version=""
    def log_message(self,*args):pass
    def setup(self):
        self.request.settimeout(8)
        super().setup()
    def reply(self,status,body=None):
        raw=b"" if body is None else json.dumps(body,separators=(",",":")).encode()
        self.send_response(status)
        self.send_header("Content-Type","application/json; charset=utf-8")
        self.send_header("Cache-Control","no-store")
        self.send_header("X-Content-Type-Options","nosniff")
        self.send_header("Vary","Origin")
        origin=self.headers.get("Origin")
        if origin in ORIGINS:
            self.send_header("Access-Control-Allow-Origin",origin)
            self.send_header("Access-Control-Allow-Methods","POST, OPTIONS")
            self.send_header("Access-Control-Allow-Headers","authorization,apikey,content-type")
        self.send_header("Content-Length",str(len(raw)))
        self.send_header("Connection","close")
        self.end_headers()
        if raw:self.wfile.write(raw)
    def valid_route(self):
        return self.path==PATH and self.headers.get("Origin") in ORIGINS
    def do_OPTIONS(self):
        self.reply(204 if self.valid_route() else 403)
    def do_GET(self):
        self.reply(405,{"status":"invalid_request"})
    def do_POST(self):
        if not self.valid_route():
            self.reply(403,{"status":"denied"});return
        if not self.server.enabled:
            self.reply(503,{"status":"disabled"});return
        if self.headers.get("Transfer-Encoding") or self.headers.get("Content-Encoding"):
            self.reply(400,{"status":"invalid_request"});return
        lengths=self.headers.get_all("Content-Length",[])
        try:
            if len(lengths)!=1 or not lengths[0].isdigit():raise ValueError()
            n=int(lengths[0])
            if not 1<=n<=512:raise ValueError()
            raw=self.rfile.read(n)
            if len(raw)!=n:raise ValueError()
        except (ValueError,OSError):
            self.reply(400,{"status":"invalid_request"});return
        try:
            if os.environ.get("PITACCO_99FOOD_MULTISHOP_COURIER_ENABLED")=="true":
                status,result=handle(raw,self.headers.get("Authorization"),self.headers.get("apikey"),
                    None,None,None,enabled=True,resolve=route_courier)
            else:
                with mutation_token() as token:
                    status,result=handle(raw,self.headers.get("Authorization"),self.headers.get("apikey"),
                        Database(),ProductionReader(lambda:token),
                        ProductionWriter(lambda:token,own_delivery_enabled=True),enabled=True)
        except Exception:
            status,result=503,{"status":"unavailable"}
        self.reply(status,result)

class CourierServer(HTTPServer):
    # Bounded serial execution: no concurrent PIN sends at the host boundary.
    request_queue_size=8
    def handle_error(self,request,address):pass

def main():
    if os.geteuid()!=0:raise ValueError("root_required")
    os.umask(0o077)
    with CourierServer(("127.0.0.1",18797),Handler) as server:
        server.enabled=os.environ.get("PITACCO_99FOOD_PRODUCTION_COURIER_ENABLED")=="true"
        print("99FOOD_COURIER_READY" if server.enabled else "99FOOD_COURIER_DISABLED",flush=True)
        server.serve_forever(poll_interval=.25)

if __name__=="__main__":
    try:main()
    except Exception:raise SystemExit("99FOOD_COURIER_START_BLOCKED") from None
