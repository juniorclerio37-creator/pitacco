import hashlib
import io
import json
import unittest
import urllib.error

from authorization_invite import APP_ID, ENDPOINT, LIFETIME, InviteError, generate_invite, validate_url, NoRedirect

NOW = 1797500000
SECRET = b"synthetic-test-secret"
LINK = f"https://merchant.99app.com/pt-BR/manager/app-authorize?app_id={APP_ID}&uid=123&time={NOW}&sign={'a'*32}&&scope=1"

class Response(io.BytesIO):
    status = 200

class Opener:
    def __init__(self, result=None, raw=None, error=None):
        self.raw = raw if raw is not None else json.dumps(result).encode()
        self.error = error
        self.calls = []
    def open(self, request, timeout):
        self.calls.append((request, timeout))
        if self.error:
            raise self.error
        return Response(self.raw)

class InviteTest(unittest.TestCase):
    def generate(self, opener):
        return generate_invite(SECRET, clock=lambda: NOW, opener=opener)
    def test_official_post_exact_int64_and_signature(self):
        opener = Opener({"errno": 0, "data": {"url": LINK}})
        self.assertEqual(self.generate(opener), (LINK, NOW + LIFETIME))
        self.assertEqual(len(opener.calls), 1)
        request, timeout = opener.calls[0]
        self.assertEqual((request.full_url, request.get_method(), timeout), (ENDPOINT, "POST", 10))
        params = json.loads(request.data)
        self.assertEqual(params, {"app_id": APP_ID, "timestamp": NOW,
            "sign": hashlib.md5(f"app_id={APP_ID}&timestamp={NOW}".encode()+SECRET).hexdigest()})
        self.assertNotIn(SECRET, request.data)
    def test_url_rejects_untrusted_destinations(self):
        for url in (LINK.replace("https", "http"), LINK.replace("merchant.99app.com", "merchant.99app.com.evil.test"),
                    LINK.replace("merchant.99app.com", "evil.test@merchant.99app.com"),
                    LINK.replace("merchant.99app.com", "merchant.99app.com:443"), LINK + "#fragment",
                    LINK.replace("/pt-BR/", "/redirect/"), LINK + "&app_id=123", LINK.replace(str(APP_ID), "123"),
                    LINK.replace("uid=123", "uid="), LINK.replace("a"*32, "bad"), LINK + "\n"):
            with self.subTest(url=url), self.assertRaises(InviteError):
                validate_url(url, NOW)
    def test_expired_future_and_valid_boundary(self):
        for time_value in (NOW - LIFETIME, NOW + 301):
            with self.assertRaises(InviteError):
                validate_url(LINK.replace(str(NOW), str(time_value)), NOW)
        self.assertEqual(validate_url(LINK, NOW + LIFETIME - 1)[1], NOW + LIFETIME)
    def test_provider_errors_and_malformed_responses(self):
        for body in ({"errno": 110006, "errmsg": SECRET.decode()},
                     {"errno": False, "data": {"url": LINK}},
                     {"errno": 0}, {"errno": 0, "data": {"url": None}}, []):
            with self.assertRaises(InviteError) as ctx:
                self.generate(Opener(body))
            self.assertNotIn(SECRET.decode(), str(ctx.exception))
    def test_http_error_does_not_leak_response_or_retry(self):
        opener = Opener(error=urllib.error.HTTPError(ENDPOINT, 403, SECRET.decode(), {}, None))
        with self.assertRaisesRegex(InviteError, "^HTTP_403$"):
            self.generate(opener)
        self.assertEqual(len(opener.calls), 1)
    def test_duplicate_json_and_size_limit(self):
        for raw in (b'{"errno":0,"errno":0}', b"x"*65537, b"{"):
            with self.assertRaises(InviteError):
                self.generate(Opener(raw=raw))
    def test_no_redirect(self):
        self.assertIsNone(NoRedirect().redirect_request(None, None, 302, "", {}, "https://evil.test"))
    def test_bad_credential_never_calls_provider(self):
        opener = Opener({})
        with self.assertRaises(InviteError):
            generate_invite(b"short", opener=opener)
        self.assertEqual(opener.calls, [])

if __name__ == "__main__":
    unittest.main()
