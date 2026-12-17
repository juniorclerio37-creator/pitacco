#!/usr/bin/env python3
"""Systemd entry point; explicit production cutover required for ACK."""
import os
from pathlib import Path
from event_codec import EventCodec
from inbox import Inbox
from receiver import Receiver
from multishop_receiver_host import build_inbox

def main():
    os.umask(0o077)
    credentials=Path(os.environ["CREDENTIALS_DIRECTORY"])
    secret=(credentials/"pitacco-99food-production-app-secret").read_bytes()
    relay=(credentials/"pitacco-99food-production-relay-key").read_text(encoding="ascii")
    codec=EventCodec((credentials/"pitacco-99food-production-inbox-key").read_bytes())
    inbox=Inbox(Path("/var/lib/pitacco-99food-production/inbox"),codec=codec)
    inbox=build_inbox(inbox,credentials,Path("/var/lib/pitacco-99food-production/inbox"))
    enabled=os.environ.get("PITACCO_99FOOD_PRODUCTION_RECEIVER_ENABLED")=="true"
    cutover=int(os.environ["PITACCO_99FOOD_PRODUCTION_CUTOVER"]) if enabled else None
    if enabled and cutover<=0:raise ValueError("cutover_required")
    with Receiver(("127.0.0.1",18796),inbox,secret,relay,enabled=enabled,signed_public=True,cutover=cutover) as service:
        print("99FOOD_LOCAL_RECEIVER_ENABLED" if enabled else "99FOOD_LOCAL_RECEIVER_DISABLED",flush=True)
        service.serve_forever(poll_interval=0.25)

if __name__=="__main__":
    try:main()
    except Exception:raise SystemExit("99FOOD_RECEIVER_START_BLOCKED") from None
