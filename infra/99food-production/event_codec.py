"""Authenticated encryption for production webhook payloads.

AES-256-GCM with random 96-bit nonces; bind ciphertext to the verified digest.
The host must supply a dedicated 32-byte key, not a provider token or secret.
No fallback to plaintext when the encrypted queue is required.
"""
import hashlib
import hmac
import os
import re

class EventCodec:
    def __init__(self,key):
        from cryptography.hazmat.primitives.ciphers.aead import AESGCM
        if not isinstance(key,bytes) or len(key)!=32:
            raise ValueError("invalid_inbox_key")
        self.aead=AESGCM(key)

    @staticmethod
    def aad(digest):
        if not isinstance(digest,str) or not re.fullmatch("[a-f0-9]{64}",digest):
            raise ValueError("invalid_digest")
        return b"pitacco-99food-production-inbox-v1:"+digest.encode("ascii")

    def seal(self,raw,digest):
        if not isinstance(raw,bytes) or not hmac.compare_digest(hashlib.sha256(raw).hexdigest(),digest):
            raise ValueError("invalid_payload_digest")
        nonce=os.urandom(12)
        return b"\x01"+nonce+self.aead.encrypt(nonce,raw,self.aad(digest))

    def open(self,payload,digest):
        if not isinstance(payload,bytes) or len(payload)<30 or payload[0]!=1:
            raise ValueError("invalid_ciphertext")
        try:
            raw=self.aead.decrypt(payload[1:13],payload[13:],self.aad(digest))
        except Exception:
            raise ValueError("inbox_authentication_failed") from None
        if not hmac.compare_digest(hashlib.sha256(raw).hexdigest(),digest):
            raise ValueError("invalid_payload_digest")
        return raw

def host_codec():
    from cache_current_token import ROOT,check_private,decrypt
    check_private(ROOT,0o700,True)
    return EventCodec(decrypt(ROOT/"inbox-key.cred","pitacco-99food-production-inbox-key"))
