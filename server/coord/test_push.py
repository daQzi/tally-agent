import base64
import json
import os
import secrets
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import push
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from fastapi import HTTPException
from test_coord import _asgi_request, coord_app


def _sign_push(priv: Ed25519PrivateKey, action: str, payload: dict, *, ts_ms: int, nonce: str | None = None) -> dict:
    pub_hex = priv.public_key().public_bytes_raw().hex()
    req_nonce = nonce or secrets.token_hex(16)
    payload_str = json.dumps(payload, separators=(",", ":"))
    msg = f"tally-push-v1:{action}:{pub_hex}:{ts_ms}:{req_nonce}:{payload_str}".encode("utf-8")
    return {
        "endpoint": pub_hex,
        "timestamp": ts_ms,
        "nonce": req_nonce,
        "payload": payload_str,
        "signature": priv.sign(msg).hex(),
    }


class BlindPushRelayTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dispatched: list[dict] = []
        self.coord = coord_app.CoordStore(str(Path(tmp.name) / "coord.db"))
        self.addCleanup(self.coord.close)
        self.store = push.PushStore(
            str(Path(tmp.name) / "push.db"),
            dispatch_fn=lambda env: self.dispatched.append(env) or True,
        )
        self.addCleanup(self.store.close)
        self.enterContext(patch.object(coord_app, "_store", self.coord))
        self.enterContext(patch.object(push, "_push_store", self.store))
        self.now = push.now_ms()
        self.enterContext(patch.object(push, "now_ms", lambda: self.now))
        self.key = Ed25519PrivateKey.generate()

    def test_register_send_blind_envelope_and_unregister(self):
        reg_body = _sign_push(
            self.key,
            "register",
            {
                "provider": "apns",
                "platform": "ios",
                "token": "apns-device-token-abc",
                "device_code": "123 456 789",
                "blind_key_id": "bk-1",
            },
            ts_ms=self.now,
        )
        status, _, reg_res = _asgi_request("POST", "/v1/push/register", json_body=reg_body)
        self.assertEqual(status, 200)
        self.assertEqual(reg_res["token_count"], 1)

        cipher = base64.b64encode(os.urandom(48)).decode("ascii")
        nonce_b64 = base64.b64encode(os.urandom(12)).decode("ascii")
        send_body = _sign_push(
            self.key,
            "send",
            {
                "ciphertext_b64": cipher,
                "nonce_b64": nonce_b64,
                "urgency": "high",
                "ttl_sec": 120,
                "collapse_key": "pin-1",
            },
            ts_ms=self.now,
        )
        status, _, send_res = _asgi_request("POST", "/v1/push/send", json_body=send_body)
        self.assertEqual(status, 200)
        self.assertEqual(send_res["dispatched"], 1)
        self.assertEqual(len(self.dispatched), 1)
        self.assertEqual(self.dispatched[0]["ciphertext_b64"], cipher)
        self.assertEqual(self.dispatched[0]["provider"], "apns")

        # Replaying the exact signed request nonce must fail
        status_replay, _, replay_res = _asgi_request("POST", "/v1/push/send", json_body=send_body)
        self.assertEqual(status_replay, 409)
        self.assertEqual(replay_res["detail"], "replayed_nonce")

        unreg_body = _sign_push(
            self.key,
            "unregister",
            {"provider": "apns", "token": "apns-device-token-abc"},
            ts_ms=self.now,
        )
        status_unreg, _, unreg_res = _asgi_request("POST", "/v1/push/unregister", json_body=unreg_body)
        self.assertEqual(status_unreg, 200)
        self.assertEqual(unreg_res["removed"], 1)

    def test_dispatch_outcomes_are_per_target(self):
        params = {"ciphertext_b64": "YWJj", "nonce_b64": base64.b64encode(os.urandom(12)).decode()}
        def send():
            return self.store.send_blind_push("host", params=params)

        self.assertEqual(send()["mode"], "no_targets")
        targets = [dict(provider="apns", platform="ios", token=t, blind_key_id="key") for t in ("a", "b")]
        with patch.object(self.store, "list_registrations", return_value=targets):
            self.store.dispatch_fn = None
            self.store.upstream_webhook_url = ""
            self.assertEqual(send()["mode"], "relay_unconfigured")
            self.store.dispatch_fn = lambda _: False
            self.assertEqual(send()["mode"], "failed")
            def dispatch(item):
                if item["token"] == "a":
                    raise TimeoutError()
                return True
            self.store.dispatch_fn = dispatch
            result = send()
            self.assertEqual((result["mode"], result["attempted"], result["dispatched"]), ("partial", 2, 1))

    def test_rejects_plaintext_fields_and_bad_signature(self):
        cipher = base64.b64encode(b"encrypted-bytes").decode("ascii")
        nonce_b64 = base64.b64encode(os.urandom(12)).decode("ascii")
        plaintext_leak = _sign_push(
            self.key,
            "send",
            {
                "ciphertext_b64": cipher,
                "nonce_b64": nonce_b64,
                "headline": "MUST_REJECT_PLAINTEXT",
            },
            ts_ms=self.now,
        )
        status, _, res = _asgi_request("POST", "/v1/push/send", json_body=plaintext_leak)
        self.assertEqual(status, 400)
        self.assertEqual(res["detail"], "plaintext_fields_rejected")

        bad_sig = _sign_push(self.key, "send", {"ciphertext_b64": cipher, "nonce_b64": nonce_b64}, ts_ms=self.now)
        bad_sig["signature"] = "0" * 128
        status_bad, _, _ = _asgi_request("POST", "/v1/push/send", json_body=bad_sig)
        self.assertEqual(status_bad, 401)


if __name__ == "__main__":
    unittest.main()
