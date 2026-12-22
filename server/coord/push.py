import base64
import binascii
import hashlib
import json
import os
import sqlite3
import threading
import time
import urllib.error
import urllib.request
from typing import Any, Callable

from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey
from fastapi import APIRouter, Header, HTTPException
from pydantic import BaseModel, Field

PREFIX = "/v1/push"
MAX_CLOCK_SKEW_MS = 300_000
NONCE_RETENTION_MS = MAX_CLOCK_SKEW_MS * 2
MAX_TOKENS_PER_ENDPOINT = 16
MAX_TOKEN_LEN = 512
MAX_CIPHERTEXT_BYTES = 1400
MAX_NONCE_BYTES = 32
ALLOWED_PLATFORMS = {"ios", "android", "web", "webhook"}
ALLOWED_PROVIDERS = {"apns", "fcm", "webpush", "relay"}
ALLOWED_SEND_KEYS = {"ciphertext_b64", "nonce_b64", "urgency", "ttl_sec", "collapse_key"}
PUSH_DB_PATH = os.environ.get("PUSH_DB_PATH", "/data/push.sqlite")
CLOUD_VERIFY_PUBKEY_ENV = "TALLY_CLOUD_VERIFY_PUBKEY"
DEFAULT_FREE_DAILY_PUSH_LIMIT = 30


def _decode_b64_flexible(raw: str) -> bytes:
    cleaned = (raw or "").strip()
    if not cleaned:
        raise ValueError("empty")
    padded = cleaned + "=" * ((4 - len(cleaned) % 4) % 4)
    try:
        return base64.urlsafe_b64decode(padded.encode("ascii"))
    except (binascii.Error, ValueError):
        return base64.b64decode(padded.encode("ascii"))


def verify_cloud_push_quota_token(
    auth_header: str,
    pubkey_b64: str,
    endpoint: str,
    current_ms: int,
) -> int:
    """Verifies an Ed25519-signed `pq1.<payload_b64>.<sig_b64>` quota token issued by tally-cloud.

    Returns the verified daily push limit for this endpoint.
    """
    clean_pub = (pubkey_b64 or "").strip()
    if not clean_pub:
        return 0
    header = (auth_header or "").strip()
    if not header:
        return DEFAULT_FREE_DAILY_PUSH_LIMIT
    if not header.startswith("Bearer "):
        raise HTTPException(status_code=401, detail="invalid_push_quota_token")
    token = header[7:].strip()
    parts = token.split(".")
    if len(parts) != 3 or parts[0] != "pq1":
        raise HTTPException(status_code=401, detail="invalid_push_quota_token")
    payload_b64, sig_b64 = parts[1], parts[2]
    try:
        pk = Ed25519PublicKey.from_public_bytes(_decode_b64_flexible(clean_pub))
        pk.verify(_decode_b64_flexible(sig_b64), payload_b64.encode("ascii"))
        claims = json.loads(_decode_b64_flexible(payload_b64).decode("utf-8"))
    except (InvalidSignature, ValueError, KeyError):
        raise HTTPException(status_code=401, detail="invalid_push_quota_token") from None
    if not isinstance(claims, dict):
        raise HTTPException(status_code=401, detail="invalid_push_quota_token")
    if int(claims.get("exp", 0)) < current_ms:
        raise HTTPException(status_code=401, detail="expired_push_quota_token")
    bound_ep = str(claims.get("ep", "")).strip().lower()
    if bound_ep and bound_ep != endpoint.lower():
        raise HTTPException(status_code=403, detail="push_token_endpoint_mismatch")
    return max(1, int(claims.get("daily_push_limit", DEFAULT_FREE_DAILY_PUSH_LIMIT)))


class SignedPushRequest(BaseModel):
    endpoint: str = Field(pattern="^[a-f0-9]{64}$")
    timestamp: int
    nonce: str = Field(pattern="^[a-f0-9]{32}$")
    payload: str = Field(max_length=2048)
    signature: str = Field(pattern="^[a-f0-9]{128}$")


def now_ms() -> int:
    return int(time.time() * 1000)


def _require(condition: Any, detail: str, status: int = 400) -> None:
    if not condition:
        raise HTTPException(status_code=status, detail=detail)


def _token_hash(provider: str, token: str) -> str:
    return hashlib.sha256(f"{provider}:{token}".encode("utf-8")).hexdigest()


def _default_upstream_dispatch(webhook_url: str, envelope: dict[str, Any]) -> bool:
    if not webhook_url:
        return False
    body = json.dumps(envelope, separators=(",", ":")).encode("utf-8")
    req = urllib.request.Request(
        webhook_url,
        data=body,
        headers={"Content-Type": "application/json", "User-Agent": "Tally-Coord-Push/1"},
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=4.0) as resp:
            return 200 <= resp.status < 300
    except (urllib.error.URLError, TimeoutError, ValueError):
        return False


class PushStore:
    """Thread-safe blind push target registry & nonce guard with zero plaintext storage."""

    def __init__(
        self,
        db_path: str = PUSH_DB_PATH,
        upstream_webhook_url: str | None = None,
        dispatch_fn: Callable[[dict[str, Any]], bool] | None = None,
        cloud_verify_pubkey: str | None = None,
    ) -> None:
        self.db_path = db_path
        self.upstream_webhook_url = (
            os.environ.get("TALLY_PUSH_UPSTREAM_URL", "").strip()
            if upstream_webhook_url is None
            else upstream_webhook_url.strip()
        )
        self.cloud_verify_pubkey = (
            os.environ.get(CLOUD_VERIFY_PUBKEY_ENV, "").strip()
            if cloud_verify_pubkey is None
            else cloud_verify_pubkey.strip()
        )
        self.dispatch_fn = dispatch_fn
        self._lock = threading.Lock()
        self._conn = self._open_db(db_path)

    @staticmethod
    def _open_db(db_path: str) -> sqlite3.Connection:
        if db_path != ":memory:":
            os.makedirs(os.path.dirname(db_path) or "/data", exist_ok=True)
        conn = sqlite3.connect(db_path, timeout=15.0, check_same_thread=False)
        conn.row_factory = sqlite3.Row
        conn.execute("PRAGMA journal_mode=WAL;")
        conn.execute("PRAGMA synchronous=NORMAL;")
        conn.execute(
            """
            CREATE TABLE IF NOT EXISTS push_registrations (
                endpoint TEXT NOT NULL,
                token_hash TEXT NOT NULL,
                provider TEXT NOT NULL,
                platform TEXT NOT NULL,
                token TEXT NOT NULL,
                device_code TEXT NOT NULL DEFAULT '',
                blind_key_id TEXT NOT NULL DEFAULT '',
                updated_at_ms INTEGER NOT NULL,
                PRIMARY KEY (endpoint, token_hash)
            );
            """
        )
        conn.execute(
            """
            CREATE TABLE IF NOT EXISTS push_nonces (
                endpoint TEXT NOT NULL,
                nonce TEXT NOT NULL,
                created_at_ms INTEGER NOT NULL,
                PRIMARY KEY (endpoint, nonce)
            );
            """
        )
        conn.execute(
            """
            CREATE TABLE IF NOT EXISTS push_daily_counts (
                endpoint TEXT NOT NULL,
                day_key TEXT NOT NULL,
                sent_count INTEGER NOT NULL DEFAULT 0,
                PRIMARY KEY (endpoint, day_key)
            );
            """
        )
        conn.commit()
        return conn

    def close(self) -> None:
        with self._lock:
            self._conn.close()

    def consume_daily_quota(self, endpoint: str, limit: int, current_ms: int | None = None) -> None:
        if limit <= 0:
            return
        ts = now_ms() if current_ms is None else current_ms
        day_key = time.strftime("%Y-%m-%d", time.gmtime(ts / 1000.0))
        with self._lock:
            row = self._conn.execute(
                "SELECT sent_count FROM push_daily_counts WHERE endpoint = ? AND day_key = ?",
                (endpoint, day_key),
            ).fetchone()
            used = int(row["sent_count"]) if row is not None else 0
            if used >= limit:
                raise HTTPException(status_code=429, detail="push_quota_exceeded")
            self._conn.execute(
                """
                INSERT INTO push_daily_counts(endpoint, day_key, sent_count) VALUES (?, ?, 1)
                ON CONFLICT(endpoint, day_key) DO UPDATE SET sent_count = sent_count + 1;
                """,
                (endpoint, day_key),
            )
            self._conn.commit()

    def consume_nonce(self, endpoint: str, nonce: str, current_ms: int | None = None) -> None:
        ts = now_ms() if current_ms is None else current_ms
        cutoff = ts - NONCE_RETENTION_MS
        with self._lock:
            self._conn.execute("DELETE FROM push_nonces WHERE created_at_ms < ?", (cutoff,))
            try:
                self._conn.execute(
                    "INSERT INTO push_nonces(endpoint, nonce, created_at_ms) VALUES (?, ?, ?)",
                    (endpoint, nonce, ts),
                )
            except sqlite3.IntegrityError:
                raise HTTPException(status_code=409, detail="replayed_nonce") from None
            self._conn.commit()

    def register(
        self,
        endpoint: str,
        *,
        provider: str,
        platform: str,
        token: str,
        device_code: str = "",
        blind_key_id: str = "",
        current_ms: int | None = None,
    ) -> dict[str, Any]:
        clean_provider = provider.strip().lower()
        clean_platform = platform.strip().lower()
        clean_token = token.strip()
        _require(clean_provider in ALLOWED_PROVIDERS, "invalid_provider", 400)
        _require(clean_platform in ALLOWED_PLATFORMS, "invalid_platform", 400)
        _require(1 <= len(clean_token) <= MAX_TOKEN_LEN, "invalid_token", 400)

        ts = now_ms() if current_ms is None else current_ms
        thash = _token_hash(clean_provider, clean_token)
        clean_code = "".join(ch for ch in str(device_code) if ch.isdigit())[:16]
        clean_key_id = str(blind_key_id).strip()[:64]

        with self._lock:
            self._conn.execute(
                """
                INSERT INTO push_registrations (
                    endpoint, token_hash, provider, platform, token, device_code, blind_key_id, updated_at_ms
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(endpoint, token_hash) DO UPDATE SET
                    platform = excluded.platform,
                    device_code = excluded.device_code,
                    blind_key_id = excluded.blind_key_id,
                    updated_at_ms = excluded.updated_at_ms;
                """,
                (endpoint, thash, clean_provider, clean_platform, clean_token, clean_code, clean_key_id, ts),
            )
            rows = self._conn.execute(
                "SELECT token_hash FROM push_registrations WHERE endpoint = ? ORDER BY updated_at_ms DESC",
                (endpoint,),
            ).fetchall()
            if len(rows) > MAX_TOKENS_PER_ENDPOINT:
                for stale in rows[MAX_TOKENS_PER_ENDPOINT:]:
                    self._conn.execute(
                        "DELETE FROM push_registrations WHERE endpoint = ? AND token_hash = ?",
                        (endpoint, stale["token_hash"]),
                    )
            self._conn.commit()
            count = self._conn.execute(
                "SELECT COUNT(*) FROM push_registrations WHERE endpoint = ?",
                (endpoint,),
            ).fetchone()[0]

        return {"ok": True, "registered": True, "token_count": int(count)}

    def unregister(self, endpoint: str, *, provider: str = "", token: str = "") -> dict[str, Any]:
        clean_provider = provider.strip().lower()
        clean_token = token.strip()
        with self._lock:
            if clean_token and clean_provider:
                cur = self._conn.execute(
                    "DELETE FROM push_registrations WHERE endpoint = ? AND token_hash = ?",
                    (endpoint, _token_hash(clean_provider, clean_token)),
                )
            elif clean_token:
                cur = self._conn.execute(
                    "DELETE FROM push_registrations WHERE endpoint = ? AND token = ?",
                    (endpoint, clean_token),
                )
            else:
                cur = self._conn.execute("DELETE FROM push_registrations WHERE endpoint = ?", (endpoint,))
            self._conn.commit()
            removed = cur.rowcount
        return {"ok": True, "removed": int(removed)}

    def list_registrations(self, endpoint: str) -> list[dict[str, Any]]:
        with self._lock:
            rows = self._conn.execute(
                """
                SELECT endpoint, token_hash, provider, platform, token, device_code, blind_key_id, updated_at_ms
                FROM push_registrations
                WHERE endpoint = ?
                ORDER BY updated_at_ms DESC
                """,
                (endpoint,),
            ).fetchall()
        return [dict(row) for row in rows]

    def send_blind_push(
        self,
        endpoint: str,
        *,
        params: dict[str, Any],
    ) -> dict[str, Any]:
        unknown_keys = set(params.keys()) - ALLOWED_SEND_KEYS
        _require(not unknown_keys, "plaintext_fields_rejected", 400)

        ciphertext_b64 = params.get("ciphertext_b64")
        nonce_b64 = params.get("nonce_b64")
        _require(isinstance(ciphertext_b64, str) and ciphertext_b64, "missing_ciphertext", 400)
        _require(isinstance(nonce_b64, str) and nonce_b64, "missing_nonce", 400)

        try:
            cipher_bytes = base64.b64decode(ciphertext_b64, validate=True)
            nonce_bytes = base64.b64decode(nonce_b64, validate=True)
        except (binascii.Error, ValueError):
            raise HTTPException(status_code=400, detail="invalid_base64") from None

        _require(1 <= len(cipher_bytes) <= MAX_CIPHERTEXT_BYTES, "invalid_ciphertext_size", 400)
        _require(12 <= len(nonce_bytes) <= MAX_NONCE_BYTES, "invalid_nonce_size", 400)

        urgency = str(params.get("urgency", "high")).strip().lower()
        _require(urgency in ("high", "normal"), "invalid_urgency", 400)
        try:
            ttl_sec = int(params.get("ttl_sec", 300))
        except (TypeError, ValueError):
            raise HTTPException(status_code=400, detail="invalid_ttl") from None
        ttl_sec = max(0, min(ttl_sec, 86_400))
        collapse_key = str(params.get("collapse_key", "")).strip()[:64]

        targets = self.list_registrations(endpoint)
        if not targets:
            return {"ok": True, "targets": 0, "attempted": 0, "dispatched": 0, "mode": "no_targets"}

        dispatcher = self.dispatch_fn
        if dispatcher is None and not self.upstream_webhook_url:
            return {"ok": True, "targets": len(targets), "attempted": 0, "dispatched": 0, "mode": "relay_unconfigured"}

        dispatched = 0
        for target in targets:
            envelope = {
                "endpoint": endpoint,
                "provider": target["provider"],
                "platform": target["platform"],
                "token": target["token"],
                "blind_key_id": target["blind_key_id"],
                "ciphertext_b64": ciphertext_b64,
                "nonce_b64": nonce_b64,
                "urgency": urgency,
                "ttl_sec": ttl_sec,
                "collapse_key": collapse_key,
            }
            try:
                accepted = (dispatcher(envelope) if dispatcher is not None
                            else _default_upstream_dispatch(self.upstream_webhook_url, envelope))
            except (OSError, TimeoutError):
                accepted = False
            if accepted:
                dispatched += 1

        # Dispatch means acceptance by the upstream, never display on the device.
        mode = "dispatched" if dispatched == len(targets) else "partial" if dispatched else "failed"
        return {"ok": dispatched > 0, "targets": len(targets), "attempted": len(targets),
                "dispatched": dispatched, "mode": mode}


_push_store: PushStore | None = None


def get_push_store() -> PushStore:
    global _push_store
    if _push_store is None:
        _push_store = PushStore(PUSH_DB_PATH)
    return _push_store


def set_push_store_for_tests(store: PushStore | None) -> None:
    global _push_store
    _push_store = store


def _verify_signed_request(action: str, body: SignedPushRequest, current_ms: int) -> dict[str, Any]:
    _require(abs(body.timestamp - current_ms) < MAX_CLOCK_SKEW_MS, "check_clock", 401)
    message = f"tally-push-v1:{action}:{body.endpoint}:{body.timestamp}:{body.nonce}:{body.payload}".encode("utf-8")
    try:
        key = Ed25519PublicKey.from_public_bytes(bytes.fromhex(body.endpoint))
        key.verify(bytes.fromhex(body.signature), message)
        params = json.loads(body.payload)
    except (InvalidSignature, ValueError, RecursionError):
        raise HTTPException(status_code=401, detail="invalid_request") from None
    _require(isinstance(params, dict), "invalid_request", 401)
    return params


def router(get_push, get_coord) -> APIRouter:
    api = APIRouter()

    @api.post(PREFIX + "/register")
    def register_push(body: SignedPushRequest):
        ts = now_ms()
        params = _verify_signed_request("register", body, ts)
        _require(not get_coord().check_and_record_burst("push:" + body.endpoint), "rate_limited", 429)
        store = get_push()
        store.consume_nonce(body.endpoint, body.nonce, ts)
        return store.register(
            body.endpoint,
            provider=str(params.get("provider", "")),
            platform=str(params.get("platform", "")),
            token=str(params.get("token", "")),
            device_code=str(params.get("device_code", "")),
            blind_key_id=str(params.get("blind_key_id", "")),
            current_ms=ts,
        )

    @api.post(PREFIX + "/unregister")
    def unregister_push(body: SignedPushRequest):
        ts = now_ms()
        params = _verify_signed_request("unregister", body, ts)
        _require(not get_coord().check_and_record_burst("push:" + body.endpoint), "rate_limited", 429)
        store = get_push()
        store.consume_nonce(body.endpoint, body.nonce, ts)
        return store.unregister(
            body.endpoint,
            provider=str(params.get("provider", "")),
            token=str(params.get("token", "")),
        )

    @api.post(PREFIX + "/send")
    def send_push(body: SignedPushRequest, authorization: str = Header(default="")):
        ts = now_ms()
        params = _verify_signed_request("send", body, ts)
        _require(not get_coord().check_and_record_burst("push:" + body.endpoint), "rate_limited", 429)
        store = get_push()
        if store.cloud_verify_pubkey:
            daily_limit = verify_cloud_push_quota_token(
                authorization, store.cloud_verify_pubkey, body.endpoint, ts
            )
            store.consume_daily_quota(body.endpoint, daily_limit, ts)
        store.consume_nonce(body.endpoint, body.nonce, ts)
        return store.send_blind_push(body.endpoint, params=params)

    return api
