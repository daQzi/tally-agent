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
    return asyncio.run(
        _asgi_request_async(
            method,
            path,
            json_body=json_body,
            headers=headers,
            client_ip=client_ip,
        )
    )


async def _asgi_request_async(
    method: str,
    path: str,
    *,
    json_body: dict | None = None,
    headers: dict[str, str] | None = None,
    client_ip: str = "127.0.0.1",
) -> tuple[int, dict[str, str], dict | str]:
    """Invoke FastAPI ASGI app directly with zero external HTTP test dependencies."""
    if "?" in path:
        clean_path, qs = path.split("?", 1)
    else:
        clean_path, qs = path, ""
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
        "path": clean_path,
        "raw_path": clean_path.encode("ascii"),
        "query_string": qs.encode("ascii"),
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

    await coord_app.app(scope, receive, send)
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
        self.punch_store = coord_app.PunchRendezvousStore(offer_ttl_sec=15.0)
        coord_app.set_punch_store_for_tests(self.punch_store)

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

    def test_punch_offer_poll_answer_longpoll_wakeup_and_auth_checks(self) -> None:
        host_priv = Ed25519PrivateKey.generate()
        client_priv = Ed25519PrivateKey.generate()
        other_priv = Ed25519PrivateKey.generate()
        host_ep = host_priv.public_key().public_bytes(Encoding.Raw, PublicFormat.Raw).hex()
        client_ep = client_priv.public_key().public_bytes(Encoding.Raw, PublicFormat.Raw).hex()
        other_ep = other_priv.public_key().public_bytes(Encoding.Raw, PublicFormat.Raw).hex()

        def sign_offer(
            priv: Ed25519PrivateKey,
            *,
            target: str,
            client: str,
            stage: int = 1,
            nonce: str = "0123456789abcdef",
            nat_type: str = "cone",
            candidates: list[str] | None = None,
            ts_ms: int | None = None,
        ) -> dict:
            cands = ["198.51.100.20:42000", "[2001:db8::20]:42001"] if candidates is None else candidates
            ts = int(time.time() * 1000) if ts_ms is None else ts_ms
            msg = f"openuu-punch-offer-v1:{target}:{client}:{stage}:{nonce}:{nat_type}:{ts}:{','.join(cands)}".encode()
            return {
                "target_endpoint_id": target,
                "client_endpoint_id": client,
                "client_device_id": "android-test",
                "stage": stage,
                "nonce": nonce,
                "nat_type": nat_type,
                "candidates": cands,
                "timestamp_ms": ts,
                "signature_hex": priv.sign(msg).hex(),
            }

        def sign_answer(
            priv: Ed25519PrivateKey,
            *,
            offer_id: str,
            host: str,
            stage: int = 1,
            nat_type: str = "cone",
            cert_fp: str = "aa" * 32,
            start_delay_ms: int = 40,
            candidates: list[str] | None = None,
            ts_ms: int | None = None,
        ) -> dict:
            cands = ["203.0.113.10:51000"] if candidates is None else candidates
            ts = int(time.time() * 1000) if ts_ms is None else ts_ms
            msg = (
                f"openuu-punch-answer-v1:{offer_id}:{host}:{stage}:{nat_type}:{cert_fp}:"
                f"{start_delay_ms}:{ts}:{','.join(cands)}"
            ).encode()
            return {
                "offer_id": offer_id,
                "host_endpoint_id": host,
                "stage": stage,
                "nat_type": nat_type,
                "cert_fingerprint": cert_fp,
                "candidates": cands,
                "start_delay_ms": start_delay_ms,
                "timestamp_ms": ts,
                "signature_hex": priv.sign(msg).hex(),
            }

        # 1. Invalid offer signature -> 401
        bad_offer = sign_offer(other_priv, target=host_ep, client=client_ep)
        st_bad, _, _ = _asgi_request("POST", "/v1/punch/offer", json_body=bad_offer)
        self.assertEqual(st_bad, 401)

        # 2. Invalid candidate syntax -> 400
        bad_cand = sign_offer(client_priv, target=host_ep, client=client_ep, candidates=["not-an-ip"])
        st_cand, _, _ = _asgi_request("POST", "/v1/punch/offer", json_body=bad_cand)
        self.assertEqual(st_cand, 400)

        # 3. Invalid poll signature -> 401
        ts_poll = int(time.time() * 1000)
        bad_poll_sig = other_priv.sign(f"openuu-punch-poll-v1:{host_ep}:{ts_poll}".encode()).hex()
        st_bad_poll, _, _ = _asgi_request("GET", f"/v1/punch/poll/{host_ep}?ts={ts_poll}&sig={bad_poll_sig}&wait_ms=10")
        self.assertEqual(st_bad_poll, 401)

        # 4. Concurrent long-poll wakeup: Host starts polling, Client posts offer, Host answers, Client wakes up
        async def run_concurrent_rendezvous() -> None:
            t0 = time.monotonic()
            poll_ts = int(time.time() * 1000)
            poll_sig = host_priv.sign(f"openuu-punch-poll-v1:{host_ep}:{poll_ts}".encode()).hex()
            poll_task = asyncio.create_task(
                _asgi_request_async("GET", f"/v1/punch/poll/{host_ep}?ts={poll_ts}&sig={poll_sig}&wait_ms=4000")
            )
            await asyncio.sleep(0.05)

            offer_req = sign_offer(client_priv, target=host_ep, client=client_ep, stage=1)
            st_off, _, body_off = await _asgi_request_async("POST", "/v1/punch/offer", json_body=offer_req)
            self.assertEqual(st_off, 200)
            self.assertTrue(body_off["ok"])
            self.assertTrue(body_off["host_listening"])
            offer_id = body_off["offer_id"]

            st_poll, _, body_poll = await poll_task
            self.assertEqual(st_poll, 200)
            self.assertEqual(len(body_poll["offers"]), 1)
            self.assertEqual(body_poll["offers"][0]["offer_id"], offer_id)
            self.assertEqual(body_poll["offers"][0]["client_endpoint_id"], client_ep)
            self.assertLess(time.monotonic() - t0, 1.5)

            # Wrong host trying to answer -> 403
            wrong_ans = sign_answer(other_priv, offer_id=offer_id, host=other_ep)
            st_wrong_ans, _, _ = await _asgi_request_async("POST", "/v1/punch/answer", json_body=wrong_ans)
            self.assertEqual(st_wrong_ans, 403)

            # Wrong client trying to read answer -> 403
            wait_ts = int(time.time() * 1000)
            wrong_wait_sig = other_priv.sign(f"openuu-punch-wait-v1:{offer_id}:{other_ep}:{wait_ts}".encode()).hex()
            st_wrong_wait, _, _ = await _asgi_request_async(
                "GET", f"/v1/punch/answer/{offer_id}?client={other_ep}&ts={wait_ts}&sig={wrong_wait_sig}&wait_ms=10"
            )
            self.assertEqual(st_wrong_wait, 403)

            # Client waits for answer while Host submits answer
            wait_sig = client_priv.sign(f"openuu-punch-wait-v1:{offer_id}:{client_ep}:{wait_ts}".encode()).hex()
            wait_task = asyncio.create_task(
                _asgi_request_async(
                    "GET", f"/v1/punch/answer/{offer_id}?client={client_ep}&ts={wait_ts}&sig={wait_sig}&wait_ms=3000"
                )
            )
            await asyncio.sleep(0.05)

            ans_req = sign_answer(host_priv, offer_id=offer_id, host=host_ep, cert_fp="bb" * 32)
            st_ans, _, body_ans = await _asgi_request_async("POST", "/v1/punch/answer", json_body=ans_req)
            self.assertEqual(st_ans, 200)
            self.assertTrue(body_ans["ok"])

            st_wait, _, body_wait = await wait_task
            self.assertEqual(st_wait, 200)
            self.assertTrue(body_wait["found"])
            self.assertEqual(body_wait["answer"]["host_endpoint_id"], host_ep)
            self.assertEqual(body_wait["answer"]["cert_fingerprint"], "bb" * 32)
            self.assertEqual(body_wait["answer"]["candidates"], ["203.0.113.10:51000"])

        asyncio.run(run_concurrent_rendezvous())

        # 5. TTL expiry returns 404
        short_store = coord_app.PunchRendezvousStore(offer_ttl_sec=0.05)
        coord_app.set_punch_store_for_tests(short_store)
        st_short, _, body_short = _asgi_request(
            "POST", "/v1/punch/offer", json_body=sign_offer(client_priv, target=host_ep, client=client_ep)
        )
        self.assertEqual(st_short, 200)
        time.sleep(0.08)
        ts_exp = int(time.time() * 1000)
        exp_sig = client_priv.sign(
            f"openuu-punch-wait-v1:{body_short['offer_id']}:{client_ep}:{ts_exp}".encode()
        ).hex()
        st_exp, _, _ = _asgi_request(
            "GET", f"/v1/punch/answer/{body_short['offer_id']}?client={client_ep}&ts={ts_exp}&sig={exp_sig}&wait_ms=0"
        )
        self.assertEqual(st_exp, 404)

        # 6. Rate limiting trips 429 on target burst
        rl_store = coord_app.PunchRendezvousStore(offer_ttl_sec=15.0)
        coord_app.set_punch_store_for_tests(rl_store)
        statuses = []
        for idx in range(coord_app.PUNCH_OFFER_TARGET_LIMIT + 3):
            offer = sign_offer(client_priv, target=host_ep, client=client_ep, nonce=f"{idx + 1:016x}")
            st_rl, _, _ = _asgi_request(
                "POST", "/v1/punch/offer", json_body=offer, client_ip=f"10.1.0.{(idx % 200) + 1}"
            )
            statuses.append(st_rl)
        self.assertIn(429, statuses)

    def test_unregister_marks_offline_preserves_ownership_and_recovers(self) -> None:
        priv = Ed25519PrivateKey.generate()
        other_priv = Ed25519PrivateKey.generate()
        code = "555666777"
        pub_hex = priv.public_key().public_bytes(Encoding.Raw, PublicFormat.Raw).hex()
        other_pub_hex = other_priv.public_key().public_bytes(Encoding.Raw, PublicFormat.Raw).hex()
        proof = _pin_proof(code, "112233")
        now_ms = int(time.time() * 1000)

        def sign_unregister(key: Ed25519PrivateKey, *, pub: str, ep: str, ts_ms: int) -> dict:
            msg = f"openuu-coord-unregister-v1:{code}:{ep}:{ts_ms}".encode("utf-8")
            return {
                "device_code": code,
                "endpoint_id": ep,
                "pubkey_hex": pub,
                "timestamp_ms": ts_ms,
                "signature_hex": key.sign(msg).hex(),
            }

        # Register host
        st_reg, _, _ = _asgi_request(
            "POST",
            "/v1/register",
            json_body=_sign_register(
                priv,
                code=code,
                device_id="dev-unreg",
                device_name="Mac-Test",
                ticket="openuu://ticket-unreg",
                pin_proof_hex=proof,
                ts_ms=now_ms,
            ),
        )
        self.assertEqual(st_reg, 200)

        # Simulate active punch polling so host_listening is True
        self.punch_store._host_last_poll[pub_hex] = time.monotonic()
        self.assertTrue(self.punch_store.is_host_listening(pub_hex))

        # Before unregister: all resolve paths report online=True
        _, _, r_code = _asgi_request("GET", f"/v1/resolve/{code}", headers={"X-OpenUU-Pin-Proof": proof})
        _, _, r_ep = _asgi_request("GET", f"/v1/resolve-endpoint/{pub_hex}")
        _, _, r_batch = _asgi_request(
            "POST",
            "/v1/resolve-batch",
            json_body={"queries": [{"id": "q1", "endpoint_id": pub_hex}]},
        )
        self.assertTrue(r_code["online"])
        self.assertTrue(r_ep["online"])
        self.assertTrue(r_batch["items"][0]["online"])

        # Bad signature -> 401
        bad_sig = sign_unregister(other_priv, pub=pub_hex, ep=pub_hex, ts_ms=now_ms)
        st_bad_sig, _, _ = _asgi_request("POST", "/v1/unregister", json_body=bad_sig)
        self.assertEqual(st_bad_sig, 401)

        # Stale timestamp -> 400
        stale = sign_unregister(priv, pub=pub_hex, ep=pub_hex, ts_ms=now_ms - coord_app.MAX_CLOCK_SKEW_MS - 5000)
        st_stale, _, _ = _asgi_request("POST", "/v1/unregister", json_body=stale)
        self.assertEqual(st_stale, 400)

        # Wrong key owning different pubkey -> 403
        wrong_key = sign_unregister(other_priv, pub=other_pub_hex, ep=other_pub_hex, ts_ms=now_ms)
        st_wrong_key, _, _ = _asgi_request("POST", "/v1/unregister", json_body=wrong_key)
        self.assertEqual(st_wrong_key, 403)

        # Out-of-order stale unregister (older than latest register timestamp) must NOT flip device offline
        older_unreg = sign_unregister(priv, pub=pub_hex, ep=pub_hex, ts_ms=now_ms - 500)
        st_old_unreg, _, body_old_unreg = _asgi_request("POST", "/v1/unregister", json_body=older_unreg)
        self.assertEqual(st_old_unreg, 200)
        self.assertTrue(body_old_unreg["ok"])
        self.assertFalse(body_old_unreg["offline"])
        self.assertTrue(self.punch_store.is_host_listening(pub_hex))
        _, _, r_still_on = _asgi_request("GET", f"/v1/resolve-endpoint/{pub_hex}")
        self.assertTrue(r_still_on["online"])

        # Valid unregister -> immediately offline everywhere, punch listener cleared
        valid_unreg_ts = int(time.time() * 1000) + 10
        valid_unreg = sign_unregister(priv, pub=pub_hex, ep=pub_hex, ts_ms=valid_unreg_ts)
        st_unreg, _, body_unreg = _asgi_request("POST", "/v1/unregister", json_body=valid_unreg)
        self.assertEqual(st_unreg, 200)
        self.assertTrue(body_unreg["ok"])
        self.assertTrue(body_unreg["offline"])
        self.assertFalse(self.punch_store.is_host_listening(pub_hex))

        _, _, r_code_off = _asgi_request("GET", f"/v1/resolve/{code}", headers={"X-OpenUU-Pin-Proof": proof})
        _, _, r_ep_off = _asgi_request("GET", f"/v1/resolve-endpoint/{pub_hex}")
        _, _, r_batch_off = _asgi_request(
            "POST",
            "/v1/resolve-batch",
            json_body={"queries": [{"id": "q1", "endpoint_id": pub_hex}]},
        )
        self.assertFalse(r_code_off["online"])
        self.assertFalse(r_ep_off["online"])
        self.assertFalse(r_batch_off["items"][0]["online"])

        # Ownership protection remains intact after unregister (hijack attempt -> 403)
        st_hijack, _, _ = _asgi_request(
            "POST",
            "/v1/register",
            json_body=_sign_register(
                other_priv,
                code=code,
                device_id="attacker",
                device_name="Attacker",
                ticket="openuu://bad",
                pin_proof_hex=proof,
                ts_ms=int(time.time() * 1000),
            ),
        )
        self.assertEqual(st_hijack, 403)

        # Re-registering with identical payload bypasses RAM throttle and restores online=True persistently
        rereg_ts = valid_unreg_ts + 100
        st_rereg, _, _ = _asgi_request(
            "POST",
            "/v1/register",
            json_body=_sign_register(
                priv,
                code=code,
                device_id="dev-unreg",
                device_name="Mac-Test",
                ticket="openuu://ticket-unreg",
                pin_proof_hex=proof,
                ts_ms=rereg_ts,
            ),
        )
        self.assertEqual(st_rereg, 200)
        _, _, r_back = _asgi_request("GET", f"/v1/resolve-endpoint/{pub_hex}")
        self.assertTrue(r_back["online"])

        # Delayed unregister from prior host generation (< rereg_ts) must still be ignored
        self.punch_store._host_last_poll[pub_hex] = time.monotonic()
        st_delayed, _, body_delayed = _asgi_request("POST", "/v1/unregister", json_body=valid_unreg)
        self.assertEqual(st_delayed, 200)
        self.assertFalse(body_delayed["offline"])
        self.assertTrue(self.punch_store.is_host_listening(pub_hex))
        _, _, r_still_back = _asgi_request("GET", f"/v1/resolve-endpoint/{pub_hex}")
        self.assertTrue(r_still_back["online"])

        reopened = coord_app.CoordStore(self.db_path, heartbeat_db_interval_ms=60_000)
        try:
            row = reopened.get_by_endpoint(pub_hex)
            self.assertIsNotNone(row)
            self.assertEqual(row["is_offline"], 0)
            self.assertEqual(row["last_register_client_ts_ms"], rereg_ts)
        finally:
            reopened.close()

    def test_legacy_sqlite_migration_adds_is_offline(self) -> None:
        import sqlite3

        legacy_path = os.path.join(self.tmpdir.name, "legacy.sqlite")
        conn = sqlite3.connect(legacy_path)
        conn.execute(
            """
            CREATE TABLE devices (
                device_code TEXT PRIMARY KEY,
                device_id TEXT NOT NULL,
                device_name TEXT NOT NULL,
                endpoint_id TEXT NOT NULL,
                pubkey_hex TEXT NOT NULL,
                pin_proof_hex TEXT NOT NULL DEFAULT '',
                ticket TEXT NOT NULL,
                updated_at_ms INTEGER NOT NULL
            );
            """
        )
        now_ms = int(time.time() * 1000)
        conn.execute(
            "INSERT INTO devices VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
            ("987654321", "legacy-dev", "Legacy", "aa" * 32, "aa" * 32, "", "openuu://legacy", now_ms),
        )
        conn.commit()
        conn.close()

        migrated = coord_app.CoordStore(legacy_path)
        try:
            row = migrated.get_by_code("987654321")
            self.assertIsNotNone(row)
            self.assertEqual(row["is_offline"], 0)
        finally:
            migrated.close()

    def test_punch_poll_expiry_immediately_marks_resolve_and_batch_offline(self) -> None:
        priv = Ed25519PrivateKey.generate()
        pub_hex = priv.public_key().public_bytes(Encoding.Raw, PublicFormat.Raw).hex()
        code = "777888999"
        proof = _pin_proof(code, "112233")
        now_ms = int(time.time() * 1000)

        st_reg, _, _ = _asgi_request(
            "POST",
            "/v1/register",
            json_body=_sign_register(
                priv,
                code=code,
                device_id="dev-poll-live",
                device_name="Mac-Live",
                ticket="openuu://ticket-poll",
                pin_proof_hex=proof,
                ts_ms=now_ms,
            ),
        )
        self.assertEqual(st_reg, 200)

        # Simulate host entering the continuous /v1/punch/poll loop
        now_mono = time.monotonic()
        self.punch_store._ever_polled[pub_hex] = now_mono
        self.punch_store._host_last_poll[pub_hex] = now_mono

        # While listening, both /resolve-endpoint and /resolve-batch report online=True
        _, _, r_on = _asgi_request("GET", f"/v1/resolve-endpoint/{pub_hex}")
        self.assertTrue(r_on["online"])
        _, _, b_on = _asgi_request(
            "POST",
            "/v1/resolve-batch",
            json_body={"queries": [{"id": "q1", "endpoint_id": pub_hex}]},
        )
        self.assertTrue(b_on["items"][0]["online"])

        # Simulate host powering off without unregister (>25s since last poll, still within 90s register window)
        self.punch_store._host_last_poll[pub_hex] = now_mono - (coord_app.PUNCH_HOST_RECENT_POLL_SEC + 5.0)
        _, _, r_off = _asgi_request("GET", f"/v1/resolve-endpoint/{pub_hex}")
        self.assertFalse(r_off["online"])
        _, _, b_off = _asgi_request(
            "POST",
            "/v1/resolve-batch",
            json_body={"queries": [{"id": "q1", "endpoint_id": pub_hex}]},
        )
        self.assertFalse(b_off["items"][0]["online"])


if __name__ == "__main__":
    unittest.main()
