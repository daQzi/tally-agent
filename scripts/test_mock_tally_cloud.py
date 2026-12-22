#!/usr/bin/env python3
import base64
import json
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey
from mock_tally_cloud import MockTallyCloudState


def _b64u_dec(raw: str) -> bytes:
    pad = "=" * ((4 - len(raw) % 4) % 4)
    return base64.urlsafe_b64decode((raw + pad).encode("ascii"))


class MockTallyCloudTests(unittest.TestCase):
    def test_full_auth_redeem_qr_refresh_and_entitlement_signature(self):
        state = MockTallyCloudState(seed_hex="11" * 32)
        pk = Ed25519PublicKey.from_public_bytes(_b64u_dec(state.pubkey_b64))

        # 1. OTP send + verify -> Free plan with signed entitlement & economy relay token
        code, otp_resp = state.send_otp({"identifier": "dev@tally.app"})
        self.assertEqual(code, 200)
        code, login_resp = state.verify_otp({
            "challenge_id": otp_resp["challenge_id"],
            "identifier": "dev@tally.app",
            "code": "123456",
            "device": {"device_id": "mac-1", "endpoint_id": "a" * 64, "device_name": "MacBook", "platform": "macos"},
        })
        self.assertEqual(code, 200)
        access = login_resp["access_token"]
        refresh = login_resp["refresh_token"]
        env = login_resp["entitlement"]
        pk.verify(_b64u_dec(env["signature_b64"]), env["payload_b64"].encode("ascii"))
        payload = json.loads(_b64u_dec(env["payload_b64"]))
        self.assertEqual(payload["plan"], "free")
        self.assertEqual(login_resp["relay_token"]["relay_profile"], "economy")

        # 2. Redeem Pro code -> Pro plan + pro relay token + signed entitlement
        code, redeem_resp = state.redeem(f"Bearer {access}", {"code": " tally-pro3-0day-demo "})
        self.assertEqual(code, 200)
        self.assertTrue(redeem_resp["ok"])
        env_pro = redeem_resp["entitlement"]
        pk.verify(_b64u_dec(env_pro["signature_b64"]), env_pro["payload_b64"].encode("ascii"))
        payload_pro = json.loads(_b64u_dec(env_pro["payload_b64"]))
        self.assertEqual(payload_pro["plan"], "pro")
        self.assertEqual(redeem_resp["relay_token"]["relay_profile"], "pro")

        # 3. Single-use trial code cannot be double-spent
        code, _ = state.redeem(f"Bearer {access}", {"code": "TALLY-PRO7-TRIAL-0001"})
        self.assertEqual(code, 200)
        code_dup, _ = state.redeem(f"Bearer {access}", {"code": "TALLY-PRO7-TRIAL-0001"})
        self.assertEqual(code_dup, 409)

        # 4. Cross-device QR login create -> confirm -> poll
        code, qr_created = state.create_qr({"device": {"device_id": "win-1", "endpoint_id": "b" * 64}})
        self.assertEqual(code, 200)
        code, _ = state.confirm_qr(f"Bearer {access}", {"ticket": qr_created["ticket"]})
        self.assertEqual(code, 200)
        code, qr_polled = state.poll_qr(qr_created["ticket"])
        self.assertEqual(code, 200)
        self.assertEqual(qr_polled["status"], "confirmed")
        self.assertEqual(qr_polled["session"]["user"]["identifier"], "dev@tally.app")

        # 5. Refresh token rotation (old refresh token invalidated)
        code, rotated = state.refresh({"refresh_token": refresh})
        self.assertEqual(code, 200)
        self.assertNotEqual(rotated["refresh_token"], refresh)
        code_reuse, _ = state.refresh({"refresh_token": refresh})
        self.assertEqual(code_reuse, 401)


if __name__ == "__main__":
    unittest.main()
