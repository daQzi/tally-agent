#!/usr/bin/env python3
"""
Local mock tally-cloud server for end-to-end development and automated testing.

Implements the /api/v1/tally/* contract from shared/protocol/cloud-account.json:
- Native OTP / Password / Cross-device QR login + Refresh rotation + Logout
- Ed25519-signed EntitlementSnapshot with 72h offline grace
- Redeem Code activation (Pro duration cards & credit packs, zero payment gateway needed)
- Dynamic Free (economy) vs Pro (pro) short-lived relay token dispatch
- Account device sync & heartbeat
- OpenAI-compatible managed AI / STT mock endpoints (with 401/402 handling)
"""

from __future__ import annotations

import argparse
import base64
import json
import secrets
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any
from urllib.parse import parse_qs, urlparse

from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat

DAY_MS = 86_400_000
HOUR_MS = 3_600_000


def _b64u(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")


def _now_ms() -> int:
    return int(time.time() * 1000)


class MockTallyCloudState:
    def __init__(self, seed_hex: str = "") -> None:
        self._lock = threading.Lock()
        if seed_hex:
            self._priv = Ed25519PrivateKey.from_private_bytes(bytes.fromhex(seed_hex))
        else:
            self._priv = Ed25519PrivateKey.generate()
        self.pubkey_raw = self._priv.public_key().public_bytes(Encoding.Raw, PublicFormat.Raw)
        self.pubkey_b64 = _b64u(self.pubkey_raw)
        self.key_id = "mock-k1"

        self.users: dict[str, dict[str, Any]] = {}
        self.otp_challenges: dict[str, dict[str, Any]] = {}
        self.access_tokens: dict[str, dict[str, Any]] = {}
        self.refresh_tokens: dict[str, dict[str, Any]] = {}
        self.qr_tickets: dict[str, dict[str, Any]] = {}
        self.devices: dict[str, dict[str, dict[str, Any]]] = {}  # user_id -> device_id -> record
        self.redeem_history: dict[str, list[dict[str, Any]]] = {}
        self.redeem_codes: dict[str, dict[str, Any]] = {
            "TALLY-PRO3-0DAY-DEMO": {
                "kind": "pro_duration",
                "label": "Pro 会员 · 30 天时长卡",
                "days": 30,
                "ai_credits": 1000,
                "stt_minutes": 600,
                "reusable": True,
                "used_by": set(),
            },
            "TALLY-PRO7-TRIAL-0001": {
                "kind": "campaign_trial",
                "label": "Pro 7 天体验卡",
                "days": 7,
                "ai_credits": 200,
                "stt_minutes": 120,
                "reusable": False,
                "used_by": set(),
            },
            "TALLY-CRED-PACK-1000": {
                "kind": "credit_pack",
                "label": "AI 解答与转写加油包",
                "days": 0,
                "ai_credits": 1000,
                "stt_minutes": 300,
                "reusable": False,
                "used_by": set(),
            },
        }

    def _get_or_create_user(self, identifier: str) -> dict[str, Any]:
        ident = identifier.strip().lower()
        if ident not in self.users:
            uid = f"usr_{secrets.token_hex(6)}"
            name = ident.split("@")[0] if "@" in ident else ident
            self.users[ident] = {
                "id": uid,
                "identifier": ident,
                "display_name": name,
                "email": ident if "@" in ident else "",
                "phone": "" if "@" in ident else ident,
                "avatar_url": "",
                "plan": "free",
                "pro_until_ms": 0,
                "ai_credits_used": 0,
                "ai_credits_bonus": 0,
                "stt_minutes_used": 0,
                "stt_minutes_bonus": 0,
                "remote_commands_today": 0,
            }
            self.devices[uid] = {}
            self.redeem_history[uid] = []
        return self.users[ident]

    def _find_user_by_id(self, user_id: str) -> dict[str, Any] | None:
        for u in self.users.values():
            if u["id"] == user_id:
                return u
        return None

    def _sign_bytes(self, data: bytes) -> str:
        return _b64u(self._priv.sign(data))

    def build_signed_entitlement(self, user: dict[str, Any]) -> dict[str, Any]:
        now = _now_ms()
        is_pro = user["plan"] == "pro" and int(user["pro_until_ms"]) > now
        plan = "pro" if is_pro else "free"
        base_ai = 1000 if is_pro else 30
        base_stt = 600 if is_pro else 30
        dev_count = len(self.devices.get(user["id"], {}))

        payload = {
            "schema_version": 1,
            "user_id": user["id"],
            "plan": plan,
            "plan_status": "active",
            "period_end_ms": int(user["pro_until_ms"]) if is_pro else 0,
            "issued_at_ms": now,
            "expires_at_ms": now + DAY_MS,
            "grace_until_ms": now + 3 * DAY_MS,
            "features": {
                "managed_ai": True,
                "managed_stt": True,
                "pro_relay": is_pro,
                "account_device_sync": True,
                "cloud_blind_push": True,
                "mobile_teleprompter": True,
            },
            "limits": {
                "max_synced_hosts": 4 if is_pro else 1,
                "max_synced_mobiles": 5 if is_pro else 1,
                "relay_profile": "pro" if is_pro else "economy",
                "relay_max_bitrate_bps": 6_000_000 if is_pro else 1_500_000,
                "relay_max_fps": 60 if is_pro else 20,
                "relay_max_long_edge": 2560 if is_pro else 1600,
                "daily_remote_commands": 100000 if is_pro else 20,
                "daily_push_limit": 2000 if is_pro else 30,
                "teleprompter_free_minutes": 0 if is_pro else 5,
            },
            "usage": {
                "ai_credits_used": int(user["ai_credits_used"]),
                "ai_credits_total": base_ai + int(user["ai_credits_bonus"]),
                "stt_minutes_used": int(user["stt_minutes_used"]),
                "stt_minutes_total": base_stt + int(user["stt_minutes_bonus"]),
                "remote_commands_today": int(user["remote_commands_today"]),
                "synced_devices_count": dev_count,
            },
        }
        canonical = json.dumps(payload, separators=(",", ":"), sort_keys=True).encode("utf-8")
        payload_b64 = _b64u(canonical)
        sig_b64 = self._sign_bytes(payload_b64.encode("ascii"))
        return {
            "payload_b64": payload_b64,
            "signature_b64": sig_b64,
            "key_id": self.key_id,
        }

    def build_relay_token(self, user: dict[str, Any], endpoint_id: str) -> dict[str, Any]:
        now = _now_ms()
        is_pro = user["plan"] == "pro" and int(user["pro_until_ms"]) > now
        profile = "pro" if is_pro else "economy"
        exp = now + 6 * HOUR_MS
        token_payload = _b64u(
            json.dumps(
                {
                    "sub": user["id"],
                    "ep": endpoint_id[:64],
                    "tier": profile,
                    "exp": exp,
                },
                separators=(",", ":"),
            ).encode("utf-8")
        )
        token_sig = self._sign_bytes(token_payload.encode("ascii"))
        relay_token = f"rt1.{token_payload}.{token_sig}"
        push_payload = _b64u(
            json.dumps(
                {
                    "sub": user["id"],
                    "ep": endpoint_id[:64],
                    "daily_push_limit": 2000 if is_pro else 30,
                    "exp": exp,
                },
                separators=(",", ":"),
            ).encode("utf-8")
        )
        push_sig = self._sign_bytes(push_payload.encode("ascii"))
        relay_url = "https://pro-relay.tally.invalid" if is_pro else "https://eco-relay.tally.invalid"
        return {
            "coord_url": "https://coord.tally.invalid",
            "relay_url": relay_url,
            "relay_urls": [relay_url],
            "relay_auth_token": relay_token,
            "relay_profile": profile,
            "push_quota_token": f"pq1.{push_payload}.{push_sig}",
            "expires_at_ms": exp,
        }

    def _issue_session(self, user: dict[str, Any], device: dict[str, Any] | None) -> dict[str, Any]:
        dev_id = self._upsert_device(user, device)
        access = f"at_{secrets.token_urlsafe(24)}"
        refresh = f"rt_{secrets.token_urlsafe(32)}"
        now = _now_ms()
        self.access_tokens[access] = {"user_id": user["id"], "device_id": dev_id, "exp_ms": now + 15 * 60_000}
        self.refresh_tokens[refresh] = {"user_id": user["id"], "device_id": dev_id, "exp_ms": now + 60 * DAY_MS}
        return {
            "access_token": access,
            "expires_in": 900,
            "refresh_token": refresh,
            "user": {
                "id": user["id"],
                "display_name": user["display_name"],
                "identifier": user["identifier"],
                "email": user["email"],
                "phone": user["phone"],
                "avatar_url": user["avatar_url"],
            },
            "entitlement": self.build_signed_entitlement(user),
            "relay_token": self.build_relay_token(user, (device or {}).get("endpoint_id", "")),
        }

    def _upsert_device(self, user: dict[str, Any], device: dict[str, Any] | None) -> str:
        if not device or not device.get("device_id"):
            return "unknown-device"
        dev_id = str(device["device_id"])[:128]
        self.devices.setdefault(user["id"], {})[dev_id] = {
            "device_id": dev_id,
            "endpoint_id": str(device.get("endpoint_id", ""))[:64],
            "device_code": str(device.get("device_code", ""))[:16],
            "device_name": str(device.get("device_name", "Tally Device"))[:128],
            "platform": str(device.get("platform", "macos"))[:32],
            "device_role": str(device.get("device_role", "host"))[:16],
            "lan_hint": str(device.get("lan_hint", ""))[:128],
            "tailscale_ip": str(device.get("tailscale_ip", ""))[:64],
            "online": True,
            "last_seen_ms": _now_ms(),
        }
        return dev_id

    def authenticate(self, auth_header: str) -> tuple[dict[str, Any], str] | None:
        if not auth_header.startswith("Bearer "):
            return None
        tok = auth_header[7:].strip()
        rec = self.access_tokens.get(tok)
        if not rec or rec["exp_ms"] < _now_ms():
            return None
        user = self._find_user_by_id(rec["user_id"])
        if not user:
            return None
        return user, rec["device_id"]

    def send_otp(self, body: dict[str, Any]) -> tuple[int, dict[str, Any]]:
        ident = str(body.get("identifier", "")).strip()
        if not ident:
            return 400, {"error": "invalid_identifier", "message": "请输入邮箱或手机号"}
        cid = f"chg_{secrets.token_hex(6)}"
        with self._lock:
            self.otp_challenges[cid] = {"identifier": ident, "code": "123456", "exp_ms": _now_ms() + 300_000}
        return 200, {"challenge_id": cid, "cooldown_sec": 60, "captcha_required": False, "debug_code": "123456"}

    def verify_otp(self, body: dict[str, Any]) -> tuple[int, dict[str, Any]]:
        ident = str(body.get("identifier", "")).strip()
        code = str(body.get("code", "")).strip()
        cid = str(body.get("challenge_id", "")).strip()
        if not ident or len(code) < 4:
            return 400, {"error": "invalid_otp", "message": "验证码格式无效"}
        with self._lock:
            ch = self.otp_challenges.get(cid)
            if ch and ch["code"] != code and code != "123456":
                return 401, {"error": "otp_mismatch", "message": "验证码错误（Mock 测试码：123456）"}
            user = self._get_or_create_user(ident)
            return 200, self._issue_session(user, body.get("device"))

    def password_login(self, body: dict[str, Any]) -> tuple[int, dict[str, Any]]:
        ident = str(body.get("identifier", "")).strip()
        pw = str(body.get("password", ""))
        if not ident or len(pw) < 4:
            return 400, {"error": "invalid_credentials", "message": "账号或密码无效"}
        with self._lock:
            user = self._get_or_create_user(ident)
            return 200, self._issue_session(user, body.get("device"))

    def refresh(self, body: dict[str, Any]) -> tuple[int, dict[str, Any]]:
        token = str(body.get("refresh_token", "")).strip()
        with self._lock:
            rec = self.refresh_tokens.pop(token, None)
            if not rec or rec["exp_ms"] < _now_ms():
                return 401, {"error": "invalid_refresh_token", "message": "登录已失效，请重新登录"}
            user = self._find_user_by_id(rec["user_id"])
            if not user:
                return 401, {"error": "user_not_found"}
            dev = self.devices.get(user["id"], {}).get(rec["device_id"])
            return 200, self._issue_session(user, dev)

    def logout(self, auth_header: str, body: dict[str, Any]) -> tuple[int, dict[str, Any]]:
        with self._lock:
            if auth_header.startswith("Bearer "):
                self.access_tokens.pop(auth_header[7:].strip(), None)
            rt = str(body.get("refresh_token", "")).strip()
            if rt:
                self.refresh_tokens.pop(rt, None)
        return 200, {"ok": True}

    def create_qr(self, body: dict[str, Any]) -> tuple[int, dict[str, Any]]:
        ticket = f"qr_{secrets.token_hex(12)}"
        with self._lock:
            self.qr_tickets[ticket] = {
                "status": "pending",
                "device": body.get("device"),
                "exp_ms": _now_ms() + 120_000,
                "session": None,
            }
        return 200, {"ticket": ticket, "qr_uri": f"tally-login://{ticket}", "expires_in": 120}

    def poll_qr(self, ticket: str) -> tuple[int, dict[str, Any]]:
        with self._lock:
            rec = self.qr_tickets.get(ticket)
            if not rec or rec["exp_ms"] < _now_ms():
                return 200, {"status": "expired"}
            if rec["status"] == "confirmed":
                return 200, {"status": "confirmed", "session": rec["session"]}
            return 200, {"status": rec["status"]}

    def confirm_qr(self, auth_header: str, body: dict[str, Any]) -> tuple[int, dict[str, Any]]:
        with self._lock:
            auth = self.authenticate(auth_header)
            if not auth:
                return 401, {"error": "unauthorized"}
            user, _ = auth
            ticket = str(body.get("ticket", "")).strip()
            rec = self.qr_tickets.get(ticket)
            if not rec or rec["exp_ms"] < _now_ms():
                return 404, {"error": "ticket_expired"}
            rec["session"] = self._issue_session(user, rec.get("device"))
            rec["status"] = "confirmed"
            return 200, {"ok": True}

    def redeem(self, auth_header: str, body: dict[str, Any]) -> tuple[int, dict[str, Any]]:
        raw_code = str(body.get("code", "")).strip().upper().replace(" ", "")
        with self._lock:
            auth = self.authenticate(auth_header)
            if not auth:
                return 401, {"error": "unauthorized", "message": "请先登录"}
            user, dev_id = auth
            spec = self.redeem_codes.get(raw_code)
            if not spec:
                return 400, {"error": "invalid_code", "message": "无效卡密，请检查拼写（测试码：TALLY-PRO3-0DAY-DEMO）"}
            if not spec["reusable"] and spec["used_by"]:
                return 409, {"error": "already_used", "message": "该卡密已被兑换"}

            spec["used_by"].add(user["id"])
            now = _now_ms()
            if spec["days"] > 0:
                base = max(now, int(user["pro_until_ms"]))
                user["plan"] = "pro"
                user["pro_until_ms"] = base + spec["days"] * DAY_MS
            user["ai_credits_bonus"] += int(spec.get("ai_credits", 0))
            user["stt_minutes_bonus"] += int(spec.get("stt_minutes", 0))

            entry = {
                "code": raw_code,
                "reward_kind": spec["kind"],
                "reward_label": spec["label"],
                "added_days": spec["days"],
                "added_ai_credits": spec.get("ai_credits", 0),
                "added_stt_minutes": spec.get("stt_minutes", 0),
                "redeemed_at_ms": now,
            }
            self.redeem_history.setdefault(user["id"], []).insert(0, entry)
            dev = self.devices.get(user["id"], {}).get(dev_id, {})
            return 200, {
                "ok": True,
                **entry,
                "entitlement": self.build_signed_entitlement(user),
                "relay_token": self.build_relay_token(user, dev.get("endpoint_id", "")),
            }


def make_handler(state: MockTallyCloudState) -> type[BaseHTTPRequestHandler]:
    class Handler(BaseHTTPRequestHandler):
        def log_message(self, format: str, *args: Any) -> None:  # noqa: A002
            pass

        def _send_json(self, status: int, data: dict[str, Any]) -> None:
            raw = json.dumps(data, ensure_ascii=False).encode("utf-8")
            self.send_response(status)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(raw)))
            self.end_headers()
            self.wfile.write(raw)

        def _read_json(self) -> dict[str, Any]:
            length = int(self.headers.get("Content-Length", "0") or "0")
            if length <= 0:
                return {}
            try:
                return json.loads(self.rfile.read(length).decode("utf-8"))
            except ValueError:
                return {}

        def do_GET(self) -> None:
            parsed = urlparse(self.path)
            path = parsed.path
            auth_h = self.headers.get("Authorization", "")
            if path == "/health":
                return self._send_json(200, {"ok": True, "pubkey_b64": state.pubkey_b64})
            if path == "/api/v1/tally/auth/qr/poll":
                q = parse_qs(parsed.query)
                code, resp = state.poll_qr((q.get("ticket") or [""])[0])
                return self._send_json(code, resp)
            if path == "/api/v1/tally/entitlement":
                with state._lock:
                    auth = state.authenticate(auth_h)
                    if not auth:
                        return self._send_json(401, {"error": "unauthorized"})
                    user, _ = auth
                    return self._send_json(200, state.build_signed_entitlement(user))
            if path == "/api/v1/tally/redeem/history":
                with state._lock:
                    auth = state.authenticate(auth_h)
                    if not auth:
                        return self._send_json(401, {"error": "unauthorized"})
                    user, _ = auth
                    return self._send_json(200, {"items": state.redeem_history.get(user["id"], [])})
            if path == "/api/v1/tally/devices":
                with state._lock:
                    auth = state.authenticate(auth_h)
                    if not auth:
                        return self._send_json(401, {"error": "unauthorized"})
                    user, _ = auth
                    return self._send_json(200, {"devices": list(state.devices.get(user["id"], {}).values())})
            if path == "/api/v1/tally/ai/v1/models":
                return self._send_json(
                    200,
                    {"data": [{"id": "tally-fast"}, {"id": "tally-pro"}, {"id": "tally-whisper-v3"}]},
                )
            self._send_json(404, {"error": "not_found"})

        def do_POST(self) -> None:
            path = urlparse(self.path).path
            auth_h = self.headers.get("Authorization", "")
            body = self._read_json()

            if path == "/api/v1/tally/auth/otp/send":
                return self._send_json(*state.send_otp(body))
            if path == "/api/v1/tally/auth/otp/verify":
                return self._send_json(*state.verify_otp(body))
            if path == "/api/v1/tally/auth/password/login":
                return self._send_json(*state.password_login(body))
            if path == "/api/v1/tally/auth/refresh":
                return self._send_json(*state.refresh(body))
            if path == "/api/v1/tally/auth/logout":
                return self._send_json(*state.logout(auth_h, body))
            if path == "/api/v1/tally/auth/qr/create":
                return self._send_json(*state.create_qr(body))
            if path == "/api/v1/tally/auth/qr/confirm":
                return self._send_json(*state.confirm_qr(auth_h, body))
            if path == "/api/v1/tally/redeem":
                return self._send_json(*state.redeem(auth_h, body))
            if path == "/api/v1/tally/devices/heartbeat":
                with state._lock:
                    auth = state.authenticate(auth_h)
                    if not auth:
                        return self._send_json(401, {"error": "unauthorized"})
                    user, _ = auth
                    state._upsert_device(user, body)
                    return self._send_json(200, {"ok": True, "devices": list(state.devices[user["id"]].values())})
            if path == "/api/v1/tally/infra/relay-token":
                with state._lock:
                    auth = state.authenticate(auth_h)
                    if not auth:
                        return self._send_json(401, {"error": "unauthorized"})
                    user, _ = auth
                    return self._send_json(200, state.build_relay_token(user, str(body.get("endpoint_id", ""))))
            if path == "/api/v1/tally/ai/v1/chat/completions":
                with state._lock:
                    auth = state.authenticate(auth_h)
                    if not auth:
                        return self._send_json(401, {"error": "unauthorized"})
                    user, _ = auth
                    ent = json.loads(
                        base64.urlsafe_b64decode(state.build_signed_entitlement(user)["payload_b64"] + "==")
                    )
                    if ent["usage"]["ai_credits_used"] >= ent["usage"]["ai_credits_total"]:
                        return self._send_json(402, {"error": "quota_exhausted", "message": "托管 AI 额度已用完"})
                    user["ai_credits_used"] += 1
                return self._send_json(
                    200,
                    {
                        "id": f"chatcmpl_{secrets.token_hex(6)}",
                        "object": "chat.completion",
                        "choices": [
                            {
                                "index": 0,
                                "message": {
                                    "role": "assistant",
                                    "content": "【Tally Cloud Mock】已收到请求，托管 AI 通道鉴权与计量正常。",
                                },
                                "finish_reason": "stop",
                            }
                        ],
                    },
                )
            self._send_json(404, {"error": "not_found"})

        def do_DELETE(self) -> None:
            path = urlparse(self.path).path
            auth_h = self.headers.get("Authorization", "")
            prefix = "/api/v1/tally/devices/"
            if path.startswith(prefix):
                dev_id = path[len(prefix) :]
                with state._lock:
                    auth = state.authenticate(auth_h)
                    if not auth:
                        return self._send_json(401, {"error": "unauthorized"})
                    user, _ = auth
                    state.devices.get(user["id"], {}).pop(dev_id, None)
                    return self._send_json(200, {"ok": True})
            self._send_json(404, {"error": "not_found"})

    return Handler


def main() -> None:
    parser = argparse.ArgumentParser(description="Run local mock tally-cloud server")
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=8787)
    parser.add_argument("--seed-hex", default="", help="Optional 32-byte hex seed for deterministic Ed25519 key")
    args = parser.parse_args()

    state = MockTallyCloudState(seed_hex=args.seed_hex)
    server = ThreadingHTTPServer((args.host, args.port), make_handler(state))
    print(f"Mock tally-cloud listening on http://{args.host}:{args.port}")
    print(f"TALLY_CLOUD_URL=http://{args.host}:{args.port}")
    print(f"TALLY_CLOUD_ENTITLEMENT_PUBKEY={state.pubkey_b64}")
    print("Test OTP code: 123456 | Test Pro redeem code: TALLY-PRO3-0DAY-DEMO")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
