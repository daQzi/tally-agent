import asyncio
import hashlib
import json
import os
import sys
import tempfile
import time
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
os.environ.setdefault("COORD_CORS_ORIGINS", "https://tally.example.com,https://web.example.com")
os.environ.setdefault("COORD_PUBLIC_URL", "https://coord.example.com")
os.environ.setdefault("RELAY_PUBLIC_URLS", "https://relay.example.com")

from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat

import app as coord_app


def _pin_proof(code: str, pin: str) -> str:
    return hashlib.sha256(f"openuu-pin-proof-v1:{code}:{pin}".encode("utf-8")).hexdigest()


def _sign_register(
    priv: Ed25519PrivateKey,
    *,
    code: str,
    device_id: str,
    device_name: str,
    ticket: str,
    pin_proof_hex: str,
    ts_ms: int,
) -> dict:
    pub_hex = priv.public_key().public_bytes(Encoding.Raw, PublicFormat.Raw).hex()
    if pin_proof_hex:
        msg = f"openuu-coord-v2:{code}:{pub_hex}:{ticket}:{ts_ms}:{pin_proof_hex}".encode("utf-8")
    else:
        msg = f"openuu-coord-v1:{code}:{pub_hex}:{ticket}:{ts_ms}".encode("utf-8")
    sig_hex = priv.sign(msg).hex()
    return {
        "device_code": code,
        "device_id": device_id,
        "device_name": device_name,
        "endpoint_id": pub_hex,
        "pubkey_hex": pub_hex,
        "pin_proof_hex": pin_proof_hex,
        "ticket": ticket,
        "timestamp_ms": ts_ms,
        "signature_hex": sig_hex,
    }


def _asgi_request(
    method: str,
    path: str,
    *,
    json_body: dict | None = None,
    headers: dict[str, str] | None = None,
    client_ip: str = "127.0.0.1",
) -> tuple[int, dict[str, str], dict | str]:
    """Invoke FastAPI ASGI app directly with zero external HTTP test dependencies."""
    body_bytes = json.dumps(json_body).encode("utf-8") if json_body is not None else b""
    raw_headers: list[tuple[bytes, bytes]] = []
    if json_body is not None:
        raw_headers.append((b"content-type", b"application/json"))
        raw_headers.append((b"content-length", str(len(body_bytes)).encode("ascii")))
    for k, v in (headers or {}).items():
        raw_headers.append((k.lower().encode("ascii"), v.encode("utf-8")))

    scope = {
        "type": "http",
        "asgi": {"version": "3.0"},
        "http_version": "1.1",
        "method": method.upper(),
        "scheme": "https",
        "path": path,
        "raw_path": path.encode("ascii"),
        "query_string": b"",
        "root_path": "",
        "headers": raw_headers,
        "client": (client_ip, 50000),
        "server": ("203.0.113.10", 443),
    }

    sent_status = 500
    sent_headers: dict[str, str] = {}
    chunks: list[bytes] = []
    req_delivered = False

    async def receive() -> dict:
        nonlocal req_delivered
        if not req_delivered:
            req_delivered = True
            return {"type": "http.request", "body": body_bytes, "more_body": False}
        return {"type": "http.disconnect"}

    async def send(message: dict) -> None:
        nonlocal sent_status, sent_headers
        if message["type"] == "http.response.start":
            sent_status = int(message["status"])
            sent_headers = {
                k.decode("latin1").lower(): v.decode("latin1")
                for k, v in message.get("headers", [])
            }
        elif message["type"] == "http.response.body":
            chunks.append(message.get("body", b""))

    asyncio.run(coord_app.app(scope, receive, send))
    raw_out = b"".join(chunks).decode("utf-8", errors="replace")
    try:
        parsed: dict | str = json.loads(raw_out) if raw_out else {}
    except json.JSONDecodeError:
        parsed = raw_out
    return sent_status, sent_headers, parsed


class CoordTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmpdir = tempfile.TemporaryDirectory()
        self.db_path = os.path.join(self.tmpdir.name, "coord.sqlite")
        self.store = coord_app.CoordStore(self.db_path, heartbeat_db_interval_ms=60_000)
        coord_app.set_store_for_tests(self.store)

    def tearDown(self) -> None:
        self.store.close()
        self.tmpdir.cleanup()

    def test_health_and_cors_preflight(self) -> None:
        st, _, body = _asgi_request("GET", "/health")
        self.assertEqual(st, 200)
        self.assertEqual(body, {"ok": True})

        for origin in ("https://tally.example.com", "https://web.example.com"):
            st_opt, hdrs_opt, _ = _asgi_request(
                "OPTIONS",
                "/v1/resolve/123456789",
                headers={
                    "Origin": origin,
                    "Access-Control-Request-Method": "GET",
                    "Access-Control-Request-Headers": "X-OpenUU-Pin-Proof",
                },
            )
            self.assertEqual(st_opt, 200)
            self.assertEqual(hdrs_opt.get("access-control-allow-origin"), origin)

    def test_bootstrap_only_advertises_configured_endpoints(self) -> None:
        st, _, body = _asgi_request("GET", "/v1/bootstrap")
        self.assertEqual(st, 200)
        self.assertTrue(body["ok"])
        self.assertEqual(body["coord_url"], "https://coord.example.com")
        self.assertEqual(body["relay_urls"], ["https://relay.example.com"])
        self.assertFalse(body["enable_public_fallback"])
        self.assertEqual(body["direct_domains"], [])
        self.assertNotIn("relay_auth_token", body)


    def test_register_throttling_legacy_fallback_and_rate_limit(self) -> None:
        priv = Ed25519PrivateKey.generate()
        code = "839201475"
        proof = _pin_proof(code, "654321")
        now_ms = int(time.time() * 1000)
        payload1 = _sign_register(
            priv,
            code=code,
            device_id="dev-1",
            device_name="MacBook-Pro",
            ticket="openuu://ticket-v1",
            pin_proof_hex=proof,
            ts_ms=now_ms,
        )
        st1, _, _ = _asgi_request("POST", "/v1/register", json_body=payload1)
        self.assertEqual(st1, 200)
        first_db_ts = self.store._conn.execute(
            "SELECT updated_at_ms FROM devices WHERE device_code = ?", (code,)
        ).fetchone()[0]

        # Identical heartbeat within throttle window skips SQLite write but stays fresh in memory
        time.sleep(0.02)
        payload2 = _sign_register(
            priv,
            code=code,
            device_id="dev-1",
            device_name="MacBook-Pro",
            ticket="openuu://ticket-v1",
            pin_proof_hex=proof,
            ts_ms=int(time.time() * 1000),
        )
        st2, _, _ = _asgi_request("POST", "/v1/register", json_body=payload2)
        self.assertEqual(st2, 200)
        second_db_ts = self.store._conn.execute(
            "SELECT updated_at_ms FROM devices WHERE device_code = ?", (code,)
        ).fetchone()[0]
        self.assertEqual(first_db_ts, second_db_ts)

        # Valid PIN resolve succeeds with CORS header for configured origins
        for origin in ("https://tally.example.com", "https://web.example.com"):
            st_ok, hdrs_ok, body_ok = _asgi_request(
                "GET",
                f"/v1/resolve/{code}",
                headers={"X-OpenUU-Pin-Proof": proof, "Origin": origin},
            )
            self.assertEqual(st_ok, 200)
            self.assertTrue(body_ok["found"])
            self.assertEqual(hdrs_ok.get("access-control-allow-origin"), origin)

        # Legacy host without pin_proof_hex permits resolve without header
        legacy_priv = Ed25519PrivateKey.generate()
        legacy_code = "111222333"
        st_leg_reg, _, _ = _asgi_request(
            "POST",
            "/v1/register",
            json_body=_sign_register(
                legacy_priv,
                code=legacy_code,
                device_id="dev-legacy",
                device_name="LegacyMac",
                ticket="openuu://legacy",
                pin_proof_hex="",
                ts_ms=int(time.time() * 1000),
            ),
        )
        self.assertEqual(st_leg_reg, 200)
        st_leg, _, body_leg = _asgi_request("GET", f"/v1/resolve/{legacy_code}")
        self.assertEqual(st_leg, 200)
        self.assertTrue(body_leg["found"])

        # Rotating IPs brute-forcing the same code trip per-code rate limit
        bad_proof = _pin_proof(code, "000000")
        statuses = []
        for idx in range(coord_app.CODE_MISS_LIMIT + 2):
            st_bad, _, _ = _asgi_request(
                "GET",
                f"/v1/resolve/{code}",
                headers={"X-OpenUU-Pin-Proof": bad_proof, "X-Real-IP": f"10.0.0.{idx + 1}"},
                client_ip=f"10.0.0.{idx + 1}",
            )
            statuses.append(st_bad)
        self.assertIn(429, statuses)


if __name__ == "__main__":
    unittest.main()
