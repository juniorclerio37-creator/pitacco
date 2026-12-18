#!/usr/bin/env python3
"""Opt-in probe for the official 99Food authorization-page API.

No order, token refresh, enrollment, database or runtime operation is performed.
The returned invitation is not proof of shop identity or authorization.
"""
import argparse
import datetime
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

APP_ID = 5764607618813790295
ENDPOINT = "https://openapi.99food.com/v1/auth/authorizationpage/getUrl"
ROOT = Path("/etc/pitacco/99food-production")
CREDENTIAL = "pitacco-99food-production-app-secret"
LIFETIME = 7 * 86400

class InviteError(Exception):
    pass

class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None

def unique_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise InviteError("DUPLICATE_JSON")
        result[key] = value
    return result

def validate_url(url, now):
    if not isinstance(url, str) or not 0 < len(url) <= 8192 or any(ord(c) <= 32 or ord(c) == 127 for c in url):
        raise InviteError("INVALID_URL")
    try:
        parts = urllib.parse.urlsplit(url)
        if (parts.scheme, parts.netloc, parts.path, parts.fragment) != (
            "https", "merchant.99app.com", "/pt-BR/manager/app-authorize", ""
        ):
            raise InviteError("INVALID_ORIGIN")
        params = unique_object(urllib.parse.parse_qsl(parts.query, keep_blank_values=True, max_num_fields=40))
    except ValueError:
        raise InviteError("INVALID_URL") from None
    if params.get("app_id") != str(APP_ID) or not params.get("uid"):
        raise InviteError("INVALID_APP_SCOPE")
    if not re.fullmatch(r"[0-9a-fA-F]{32}", params.get("sign", "")):
        raise InviteError("INVALID_LINK_SIGNATURE_FORMAT")
    stamp = params.get("time", "")
    if not re.fullmatch(r"[0-9]{10}", stamp):
        raise InviteError("INVALID_LINK_TIME")
    issued = int(stamp)
    if issued > now + 300 or issued + LIFETIME <= now:
        raise InviteError("LINK_EXPIRED_OR_FUTURE")
    return url, issued + LIFETIME

def generate_invite(secret, *, clock=time.time, opener=None):
    if not isinstance(secret, bytes) or not 16 <= len(secret) <= 512 or any(not 33 <= c <= 126 for c in secret):
        raise InviteError("INVALID_CREDENTIAL")
    now = int(clock())
    # Endpoint-specific app_id is an exact int64. Common request signing follows
    # the production client's documented convention; the live probe confirms
    # whether the endpoint accepts these common fields.
    params = {"app_id": APP_ID, "timestamp": now}
    canonical = "&".join(k + "=" + str(params[k]) for k in sorted(params))
    params["sign"] = hashlib.md5(canonical.encode("ascii") + secret).hexdigest()
    req = urllib.request.Request(ENDPOINT, data=json.dumps(params, separators=(",", ":")).encode("ascii"),
        headers={"Content-Type": "application/json", "Accept": "application/json", "Cache-Control": "no-store"},
        method="POST")
    if opener is None:
        opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect())
    try:
        with opener.open(req, timeout=10) as response:
            if response.status != 200:
                raise InviteError("HTTP_" + str(response.status))
            raw = response.read(65537)
    except urllib.error.HTTPError as exc:
        raise InviteError("HTTP_" + str(exc.code)) from None
    except (OSError, urllib.error.URLError):
        raise InviteError("TRANSPORT") from None
    if len(raw) > 65536:
        raise InviteError("RESPONSE_TOO_LARGE")
    try:
        result = json.loads(raw, object_pairs_hook=unique_object)
    except (ValueError, UnicodeError):
        raise InviteError("INVALID_JSON") from None
    if not isinstance(result, dict) or type(result.get("errno")) is not int:
        raise InviteError("INVALID_RESPONSE")
    if result["errno"] != 0:
        code = result["errno"]
        raise InviteError("PROVIDER_ERRNO_" + str(code) if 0 < code < 1000000000 else "PROVIDER_ERROR")
    if not isinstance(result.get("data"), dict):
        raise InviteError("INVALID_DATA")
    return validate_url(result["data"].get("url"), int(clock()))

def private_path(path, mode, directory=False):
    info = path.lstat()
    if info.st_uid != 0 or stat.S_IMODE(info.st_mode) != mode or not (
        stat.S_ISDIR(info.st_mode) if directory else stat.S_ISREG(info.st_mode)
    ):
        raise InviteError("PRIVATE_PATH_REQUIRED")

def load_secret():
    private_path(ROOT, 0o700, True)
    path = ROOT / "app-secret.cred"
    private_path(path, 0o600)
    return subprocess.run(["systemd-creds", "decrypt", "--name=" + CREDENTIAL, str(path), "-"],
        stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=10, check=True).stdout

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    modes = parser.add_mutually_exclusive_group(required=True)
    modes.add_argument("--check", action="store_true", help="only report outcome and expiration, never print the URL")
    modes.add_argument("--show-link", action="store_true", help="show the private invitation in an interactive terminal")
    args = parser.parse_args()
    if os.geteuid() != 0:
        raise InviteError("ROOT_REQUIRED")
    if args.show_link and not sys.stdout.isatty():
        raise InviteError("INTERACTIVE_TERMINAL_REQUIRED")
    os.umask(0o077)
    link, expiry = generate_invite(load_secret())
    print("99FOOD_CONVITE_GERADO_OK")
    print("VALIDADE_UTC=" + datetime.datetime.fromtimestamp(expiry, datetime.timezone.utc).isoformat())
    if args.show_link:
        print(link)

if __name__ == "__main__":
    try:
        main()
    except InviteError as exc:
        print("99FOOD_CONVITE_NAO_CONFIRMADO " + str(exc), file=sys.stderr)
        raise SystemExit(1) from None
    except Exception:
        raise SystemExit("99FOOD_CONVITE_NAO_CONFIRMADO LOCAL_ERROR") from None
