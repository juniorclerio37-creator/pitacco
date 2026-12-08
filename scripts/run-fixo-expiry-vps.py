#!/usr/bin/env python3
"""Run one leased Fixo expiry job, from the Pitacco VPS only.

No provider or Supabase secret is printed or placed in command-line arguments.
The systemd timer is installed separately, after the SQL/Edge rollout is verified.
"""
import argparse
import fcntl
import json
import subprocess
import sys
import urllib.error
import urllib.request

CONTAINER = "supabase-edge-functions"
ENDPOINT = "https://api.pitacco.com.br/functions/v1/pitacco-asaas-commercial-pix"
SAFE_STATES = {"idle", "deleted", "paid", "uncertain", "review_required", "lease_lost", "not_linked", "invalid"}

class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--run", action="store_true", help="Explicitly run the enabled worker")
    args = parser.parse_args()
    with open("/run/lock/pitacco-fixo-expiry.lock", "a", encoding="utf-8") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            print("expiry: worker already running")
            return 0
        try:
            raw = subprocess.run(
                ["docker", "inspect", "--format", "{{json .Config.Env}}", CONTAINER],
                check=True, capture_output=True, text=True, timeout=10
            ).stdout
            env = dict(entry.split("=", 1) for entry in json.loads(raw) if "=" in entry)
            secret = env.get("SUPABASE_SERVICE_ROLE_KEY")
            if not secret:
                print("expiry: service credential missing", file=sys.stderr)
                return 1
            if not args.run:
                print("expiry: configuration checked; no requests sent")
                return 0
            if env.get("PITACCO_FIXO_EXPIRY_WORKER_ENABLED") != "true":
                print("expiry: worker disabled")
                return 0
            if env.get("ASAAS_ENVIRONMENT") != "production":
                print("expiry: production provider not configured", file=sys.stderr)
                return 1
            req = urllib.request.Request(
                ENDPOINT, data=b'{"action":"expire_fixo"}',
                headers={"Authorization": "Bearer " + secret, "apikey": secret,
                         "Content-Type": "application/json", "User-Agent": "Pitacco-Fixo-Expiry/1.0"},
                method="POST"
            )
            with urllib.request.build_opener(NoRedirect()).open(req, timeout=65) as response:
                state = json.loads(response.read(2048)).get("status")
            if state not in SAFE_STATES:
                print("expiry: unrecognized result", file=sys.stderr)
                return 1
            print("expiry: " + state)
            return 0 if state in {"idle", "deleted", "paid", "review_required", "uncertain"} else 1
        except urllib.error.HTTPError as error:
            print("expiry: HTTP " + str(error.code), file=sys.stderr)
            return 1
        except Exception:
            print("expiry: transport or configuration failure", file=sys.stderr)
            return 1

if __name__ == "__main__":
    sys.exit(main())
