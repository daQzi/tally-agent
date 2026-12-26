import asyncio
import hmac
import ipaddress
import json
import os
import re
import secrets
import sqlite3
import threading
import time
from collections import defaultdict, deque
from pathlib import Path
from typing import Any

from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey
from fastapi import FastAPI, Header, HTTPException, Query, Request
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import JSONResponse
from pydantic import BaseModel, Field

if __package__:
    from . import push
else:
    import push

DB_PATH = os.environ.get("COORD_DB_PATH", "/data/coord.sqlite")
MAX_CLOCK_SKEW_MS = 300_000
ONLINE_WINDOW_MS = 90_000
HEARTBEAT_DB_WRITE_INTERVAL_MS = int(os.environ.get("HEARTBEAT_DB_WRITE_INTERVAL_MS", str(120_000)))
OWNERSHIP_TTL_MS = 30 * 86_400_000
MISS_WINDOW_SEC = 60.0
IP_MISS_LIMIT = 12
CODE_MISS_LIMIT = 15
IP_BURST_LIMIT = 90
MAX_BATCH = 32
DEFAULT_CORS_ORIGINS = [
    "http://localhost:8080",
    "http://127.0.0.1:8080",
]

app = FastAPI(title="Tally Coord", docs_url=None, redoc_url=None, openapi_url=None)


def _resolve_cors_origins() -> list[str]:
    origins = list(DEFAULT_CORS_ORIGINS)
    for key in ("COORD_CORS_ORIGINS", "CORS_ALLOW_ORIGINS"):
        extra = os.environ.get(key, "").strip()
        if extra:
            for item in extra.split(","):
                val = item.strip().rstrip("/")
                if val and val not in origins:
                    origins.append(val)
    return origins


app.add_middleware(
    CORSMiddleware,
    allow_origins=_resolve_cors_origins(),
    allow_credentials=False,
    allow_methods=["GET", "POST", "OPTIONS"],
    allow_headers=["Content-Type", "X-OpenUU-Pin-Proof", "Authorization", "X-Tally-Client"],
    max_age=3600,
)


class CoordStore:
    """Thread-safe coordinator storage with in-memory heartbeat write throttling."""

    def __init__(self, db_path: str, heartbeat_db_interval_ms: int = HEARTBEAT_DB_WRITE_INTERVAL_MS) -> None:
        self.db_path = db_path
        self.heartbeat_db_interval_ms = heartbeat_db_interval_ms
        self._db_lock = threading.Lock()
        self._rate_lock = threading.Lock()
        self._miss_ip_buckets: dict[str, deque[float]] = defaultdict(deque)
        self._miss_code_buckets: dict[str, deque[float]] = defaultdict(deque)
        self._burst_ip_buckets: dict[str, deque[float]] = defaultdict(deque)
        # code -> cached dict with last_db_write_ms, updated_at_ms, fingerprint, fields
        self._live_cache: dict[str, dict[str, Any]] = {}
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
            CREATE TABLE IF NOT EXISTS devices (
                device_code TEXT PRIMARY KEY,
                device_id TEXT NOT NULL,
                device_name TEXT NOT NULL,
                endpoint_id TEXT NOT NULL,
                pubkey_hex TEXT NOT NULL,
                pin_proof_hex TEXT NOT NULL DEFAULT '',
                ticket TEXT NOT NULL,
                updated_at_ms INTEGER NOT NULL,
                is_offline INTEGER NOT NULL DEFAULT 0,
                last_register_client_ts_ms INTEGER NOT NULL DEFAULT 0
            );
            """
        )
        cols = {str(r["name"]) for r in conn.execute("PRAGMA table_info(devices)").fetchall()}
        if "is_offline" not in cols:
            conn.execute("ALTER TABLE devices ADD COLUMN is_offline INTEGER NOT NULL DEFAULT 0;")
        if "last_register_client_ts_ms" not in cols:
            conn.execute(
                "ALTER TABLE devices ADD COLUMN last_register_client_ts_ms INTEGER NOT NULL DEFAULT 0;"
            )
        conn.execute("CREATE INDEX IF NOT EXISTS idx_devices_endpoint_id ON devices(endpoint_id);")
        conn.commit()
        return conn

    def close(self) -> None:
        with self._db_lock:
            self._conn.close()

    def _prune_deque(self, dq: deque[float], cutoff: float) -> None:
        while dq and dq[0] < cutoff:
            dq.popleft()

    def _prune_map(self, buckets: dict[str, deque[float]], cutoff: float) -> None:
        if len(buckets) > 4096:
            stale = [k for k, v in buckets.items() if not v or v[-1] < cutoff]
            for k in stale:
                del buckets[k]

    def check_and_record_burst(self, ip: str, now_mono: float | None = None) -> bool:
        now = time.monotonic() if now_mono is None else now_mono
        cutoff = now - MISS_WINDOW_SEC
        with self._rate_lock:
            self._prune_map(self._burst_ip_buckets, cutoff)
            dq = self._burst_ip_buckets[ip]
            self._prune_deque(dq, cutoff)
            if len(dq) >= IP_BURST_LIMIT:
                return True
            dq.append(now)
            return False

    def is_rate_limited(self, ip: str, code: str = "", now_mono: float | None = None) -> bool:
        now = time.monotonic() if now_mono is None else now_mono
        cutoff = now - MISS_WINDOW_SEC
        with self._rate_lock:
            dq_ip = self._miss_ip_buckets.get(ip)
            if dq_ip is not None:
                self._prune_deque(dq_ip, cutoff)
                if len(dq_ip) >= IP_MISS_LIMIT:
                    return True
            if code:
                dq_code = self._miss_code_buckets.get(code)
                if dq_code is not None:
                    self._prune_deque(dq_code, cutoff)
                    if len(dq_code) >= CODE_MISS_LIMIT:
                        return True
            return False

    def record_miss(self, ip: str, code: str = "", now_mono: float | None = None) -> bool:
        now = time.monotonic() if now_mono is None else now_mono
        cutoff = now - MISS_WINDOW_SEC
        with self._rate_lock:
            self._prune_map(self._miss_ip_buckets, cutoff)
            dq_ip = self._miss_ip_buckets[ip]
            self._prune_deque(dq_ip, cutoff)
            dq_ip.append(now)
            limited = len(dq_ip) >= IP_MISS_LIMIT
            if code:
                self._prune_map(self._miss_code_buckets, cutoff)
                dq_code = self._miss_code_buckets[code]
                self._prune_deque(dq_code, cutoff)
                dq_code.append(now)
                if len(dq_code) >= CODE_MISS_LIMIT:
                    limited = True
            return limited

    def upsert_device(
        self,
        *,
        code: str,
        device_id: str,
        device_name: str,
        endpoint_id: str,
        pubkey_hex: str,
        pin_proof_hex: str,
        ticket: str,
        now_ms: int,
        client_timestamp_ms: int = 0,
    ) -> bool:
        """Upsert device registration; returns True if persisted to SQLite, False if heartbeat-throttled in RAM."""
        fingerprint = (device_id, device_name, endpoint_id, pubkey_hex, pin_proof_hex, ticket)
        incoming_client_ts = int(client_timestamp_ms or 0)
        with self._db_lock:
            cached = self._live_cache.get(code)
            if cached is not None:
                owner = str(cached["pubkey_hex"]).lower()
                age_ms = now_ms - int(cached["updated_at_ms"])
                if owner != pubkey_hex and age_ms <= OWNERSHIP_TTL_MS:
                    raise HTTPException(status_code=403, detail="device_code owned by another key")
                if (
                    cached["fingerprint"] == fingerprint
                    and not cached.get("is_offline", False)
                    and (now_ms - int(cached["last_db_write_ms"])) < self.heartbeat_db_interval_ms
                ):
                    cached["updated_at_ms"] = now_ms
                    cached["last_register_client_ts_ms"] = max(
                        int(cached.get("last_register_client_ts_ms", 0)),
                        incoming_client_ts,
                    )
                    return False

            existing = self._conn.execute(
                "SELECT pubkey_hex, updated_at_ms, last_register_client_ts_ms FROM devices WHERE device_code = ?",
                (code,),
            ).fetchone()
            effective_client_ts = incoming_client_ts
            if existing is not None:
                owner = str(existing["pubkey_hex"]).lower()
                effective_updated = int(existing["updated_at_ms"])
                if cached is not None:
                    effective_updated = max(effective_updated, int(cached["updated_at_ms"]))
                if owner != pubkey_hex and (now_ms - effective_updated) <= OWNERSHIP_TTL_MS:
                    raise HTTPException(status_code=403, detail="device_code owned by another key")
                if owner == pubkey_hex:
                    effective_client_ts = max(
                        effective_client_ts,
                        int(existing["last_register_client_ts_ms"] or 0),
                        int(cached.get("last_register_client_ts_ms", 0)) if cached is not None else 0,
                    )

            self._conn.execute(
                """
                INSERT INTO devices (
                    device_code, device_id, device_name, endpoint_id, pubkey_hex, pin_proof_hex, ticket, updated_at_ms, is_offline, last_register_client_ts_ms
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, 0, ?)
                ON CONFLICT(device_code) DO UPDATE SET
                    device_id = excluded.device_id,
                    device_name = excluded.device_name,
                    endpoint_id = excluded.endpoint_id,
                    pubkey_hex = excluded.pubkey_hex,
                    pin_proof_hex = excluded.pin_proof_hex,
                    ticket = excluded.ticket,
                    updated_at_ms = excluded.updated_at_ms,
                    is_offline = 0,
                    last_register_client_ts_ms = CASE
                        WHEN lower(devices.pubkey_hex) = excluded.pubkey_hex
                            THEN MAX(devices.last_register_client_ts_ms, excluded.last_register_client_ts_ms)
                        ELSE excluded.last_register_client_ts_ms
                    END
                """,
                (
                    code,
                    device_id,
                    device_name,
                    endpoint_id,
                    pubkey_hex,
                    pin_proof_hex,
                    ticket,
                    now_ms,
                    effective_client_ts,
                ),
            )
            self._conn.commit()
            self._live_cache[code] = {
                "device_code": code,
                "device_id": device_id,
                "device_name": device_name,
                "endpoint_id": endpoint_id,
                "pubkey_hex": pubkey_hex,
                "pin_proof_hex": pin_proof_hex,
                "ticket": ticket,
                "updated_at_ms": now_ms,
                "is_offline": False,
                "last_register_client_ts_ms": effective_client_ts,
                "last_db_write_ms": now_ms,
                "fingerprint": fingerprint,
            }
            return True

    def mark_offline(
        self,
        *,
        code: str,
        endpoint_id: str,
        pubkey_hex: str,
        client_timestamp_ms: int | None = None,
    ) -> bool:
        """Mark a device offline without modifying updated_at_ms (preserves 30-day code ownership).

        Ignores stale out-of-order unregister requests whose client_timestamp_ms is older than
        the latest accepted registration timestamp from the same owner key.
        """
        with self._db_lock:
            row = self._conn.execute(
                "SELECT pubkey_hex, last_register_client_ts_ms FROM devices WHERE device_code = ?",
                (code,),
            ).fetchone()
            cached = self._live_cache.get(code)
            owner = ""
            if row is not None:
                owner = str(row["pubkey_hex"]).lower()
            elif cached is not None:
                owner = str(cached["pubkey_hex"]).lower()
            if not owner:
                return False
            if owner != pubkey_hex:
                raise HTTPException(status_code=403, detail="device_code owned by another key")

            latest_register_ts = 0
            if row is not None:
                latest_register_ts = max(latest_register_ts, int(row["last_register_client_ts_ms"] or 0))
            if cached is not None and str(cached["pubkey_hex"]).lower() == pubkey_hex:
                latest_register_ts = max(
                    latest_register_ts, int(cached.get("last_register_client_ts_ms", 0) or 0)
                )
            if (
                client_timestamp_ms is not None
                and latest_register_ts > 0
                and int(client_timestamp_ms) < latest_register_ts
            ):
                return False

            cur = self._conn.execute(
                """
                UPDATE devices
                SET is_offline = 1
                WHERE (device_code = ? OR endpoint_id = ?) AND lower(pubkey_hex) = ?
                """,
                (code, endpoint_id, pubkey_hex),
            )
            self._conn.commit()
            if cached is not None and str(cached["pubkey_hex"]).lower() == pubkey_hex:
                cached["is_offline"] = True
            for item in self._live_cache.values():
                if (
                    item["endpoint_id"] == endpoint_id
                    and str(item["pubkey_hex"]).lower() == pubkey_hex
                ):
                    item["is_offline"] = True
            return cur.rowcount > 0 or cached is not None

    def mark_endpoint_stale_offline(self, endpoint_id: str) -> None:
        """Demote a host to offline when live punch-poll liveness fails."""
        ep = (endpoint_id or "").strip().lower()
        if not ep:
            return
        with self._db_lock:
            self._conn.execute("UPDATE devices SET is_offline = 1 WHERE endpoint_id = ?", (ep,))
            self._conn.commit()
            for item in self._live_cache.values():
                if item.get("endpoint_id") == ep:
                    item["is_offline"] = True

    def _merge_live_row(self, row: sqlite3.Row | None) -> dict[str, Any] | None:
        if row is None:
            return None
        d = dict(row)
        cached = self._live_cache.get(d["device_code"])
        if cached is not None and int(cached["updated_at_ms"]) >= int(d["updated_at_ms"]):
            d["device_id"] = cached["device_id"]
            d["device_name"] = cached["device_name"]
            d["endpoint_id"] = cached["endpoint_id"]
            d["pubkey_hex"] = cached["pubkey_hex"]
            d["pin_proof_hex"] = cached["pin_proof_hex"]
            d["ticket"] = cached["ticket"]
            d["updated_at_ms"] = int(cached["updated_at_ms"])
            d["is_offline"] = 1 if cached.get("is_offline", False) else 0
        else:
            d["is_offline"] = 1 if d.get("is_offline", 0) else 0
        return d

    def get_by_code(self, code: str) -> dict[str, Any] | None:
        with self._db_lock:
            row = self._conn.execute("SELECT * FROM devices WHERE device_code = ?", (code,)).fetchone()
            return self._merge_live_row(row)

    def get_by_endpoint(self, endpoint_id: str) -> dict[str, Any] | None:
        with self._db_lock:
            row = self._conn.execute(
                "SELECT * FROM devices WHERE endpoint_id = ? ORDER BY updated_at_ms DESC LIMIT 1",
                (endpoint_id,),
            ).fetchone()
            best = self._merge_live_row(row)
            for cached in self._live_cache.values():
                if cached["endpoint_id"] == endpoint_id and (
                    best is None or int(cached["updated_at_ms"]) > int(best["updated_at_ms"])
                ):
                    best = dict(cached)
            return best


_store: CoordStore | None = None


def get_store() -> CoordStore:
    global _store
    if _store is None:
        _store = CoordStore(DB_PATH)
    return _store


def set_store_for_tests(store: CoordStore) -> None:
    global _store
    _store = store


PUNCH_OFFER_TTL_SEC = 15.0
PUNCH_MAX_PENDING_PER_HOST = 8
PUNCH_MAX_TOTAL_OFFERS = 4096
PUNCH_MAX_CANDIDATES = 16
PUNCH_POLL_MAX_WAIT_MS = 20_000
PUNCH_ANSWER_MAX_WAIT_MS = 5_000
PUNCH_OFFER_IP_LIMIT = 45
PUNCH_OFFER_TARGET_LIMIT = 30
PUNCH_POLL_IP_LIMIT = 120
PUNCH_HOST_RECENT_POLL_SEC = 25.0
VALID_NAT_TYPES = {"cone", "symmetric", "open_internet", "unknown"}


class PunchRendezvousStore:
    """Pure in-memory Ed25519-authenticated P2P hole-punch signaling store (zero media relay)."""

    def __init__(self, offer_ttl_sec: float = PUNCH_OFFER_TTL_SEC) -> None:
        self.offer_ttl_sec = offer_ttl_sec
        self._offers: dict[str, dict[str, Any]] = {}
        self._host_queues: dict[str, deque[str]] = defaultdict(deque)
        self._answers: dict[str, dict[str, Any]] = {}
        self._poll_waiters: dict[str, list[tuple[asyncio.AbstractEventLoop, asyncio.Event]]] = defaultdict(list)
        self._answer_waiters: dict[str, list[tuple[asyncio.AbstractEventLoop, asyncio.Event]]] = defaultdict(list)
        self._host_last_poll: dict[str, float] = {}
        self._ever_polled: dict[str, float] = {}
        self._offer_ip_buckets: dict[str, deque[float]] = defaultdict(deque)
        self._offer_target_buckets: dict[str, deque[float]] = defaultdict(deque)
        self._poll_ip_buckets: dict[str, deque[float]] = defaultdict(deque)

    @staticmethod
    def _prune_deque(dq: deque[float], cutoff: float) -> None:
        while dq and dq[0] < cutoff:
            dq.popleft()

    @staticmethod
    def _check_bucket(buckets: dict[str, deque[float]], key: str, limit: int, now: float) -> bool:
        cutoff = now - MISS_WINDOW_SEC
        if len(buckets) > 4096:
            stale = [k for k, v in buckets.items() if not v or v[-1] < cutoff]
            for k in stale:
                del buckets[k]
        dq = buckets[key]
        while dq and dq[0] < cutoff:
            dq.popleft()
        if len(dq) >= limit:
            return True
        dq.append(now)
        return False

    def check_offer_rate_limit(self, ip: str, target_ep: str, now_mono: float | None = None) -> bool:
        now = time.monotonic() if now_mono is None else now_mono
        if self._check_bucket(self._offer_ip_buckets, ip, PUNCH_OFFER_IP_LIMIT, now):
            return True
        if self._check_bucket(self._offer_target_buckets, target_ep, PUNCH_OFFER_TARGET_LIMIT, now):
            return True
        return False

    def check_poll_rate_limit(self, ip: str, now_mono: float | None = None) -> bool:
        now = time.monotonic() if now_mono is None else now_mono
        return self._check_bucket(self._poll_ip_buckets, ip, PUNCH_POLL_IP_LIMIT, now)

    @staticmethod
    def _notify_waiters(waiters: list[tuple[asyncio.AbstractEventLoop, asyncio.Event]]) -> None:
        for loop, ev in list(waiters):
            if not loop.is_closed():
                loop.call_soon_threadsafe(ev.set)

    def prune_expired(self, now_mono: float | None = None) -> None:
        now = time.monotonic() if now_mono is None else now_mono
        expired_ids = [oid for oid, item in self._offers.items() if item["expires_mono"] <= now]
        for oid in expired_ids:
            item = self._offers.pop(oid, None)
            self._answers.pop(oid, None)
            if item is not None:
                q = self._host_queues.get(item["target_endpoint_id"])
                if q is not None:
                    try:
                        q.remove(oid)
                    except ValueError:
                        pass
                    if not q:
                        self._host_queues.pop(item["target_endpoint_id"], None)
        if len(self._host_last_poll) > 4096:
            stale_hosts = [
                ep for ep, ts in self._host_last_poll.items()
                if (now - ts) > PUNCH_HOST_RECENT_POLL_SEC * 4
            ]
            for ep in stale_hosts:
                self._host_last_poll.pop(ep, None)
        if len(self._ever_polled) > 8192:
            stale_ever = [ep for ep, ts in self._ever_polled.items() if (now - ts) > 86_400.0]
            for ep in stale_ever:
                self._ever_polled.pop(ep, None)

    def has_ever_polled(self, target_ep: str) -> bool:
        return target_ep in self._ever_polled

    def is_host_listening(self, target_ep: str, now_mono: float | None = None) -> bool:
        now = time.monotonic() if now_mono is None else now_mono
        if self._poll_waiters.get(target_ep):
            return True
        last = self._host_last_poll.get(target_ep)
        return last is not None and (now - last) <= PUNCH_HOST_RECENT_POLL_SEC

    def mark_host_offline(self, endpoint_id: str) -> None:
        self._host_last_poll.pop(endpoint_id, None)
        waiters = self._poll_waiters.pop(endpoint_id, [])
        if waiters:
            self._notify_waiters(waiters)

    def create_offer(
        self,
        *,
        target_endpoint_id: str,
        client_endpoint_id: str,
        client_device_id: str,
        stage: int,
        nonce: str,
        nat_type: str,
        candidates: list[str],
        now_mono: float | None = None,
    ) -> tuple[str, bool]:
        now = time.monotonic() if now_mono is None else now_mono
        self.prune_expired(now)
        if len(self._offers) >= PUNCH_MAX_TOTAL_OFFERS:
            oldest_id = min(self._offers, key=lambda oid: self._offers[oid]["created_mono"])
            old = self._offers.pop(oldest_id, None)
            self._answers.pop(oldest_id, None)
            if old is not None:
                q_old = self._host_queues.get(old["target_endpoint_id"])
                if q_old is not None:
                    try:
                        q_old.remove(oldest_id)
                    except ValueError:
                        pass

        offer_id = secrets.token_hex(12)
        record = {
            "offer_id": offer_id,
            "target_endpoint_id": target_endpoint_id,
            "client_endpoint_id": client_endpoint_id,
            "client_device_id": client_device_id,
            "stage": stage,
            "nonce": nonce,
            "nat_type": nat_type,
            "candidates": candidates,
            "created_mono": now,
            "expires_mono": now + self.offer_ttl_sec,
            "created_at_ms": _now_ms(),
        }
        q = self._host_queues[target_endpoint_id]
        while len(q) >= PUNCH_MAX_PENDING_PER_HOST:
            dropped = q.popleft()
            self._offers.pop(dropped, None)
            self._answers.pop(dropped, None)
        self._offers[offer_id] = record
        q.append(offer_id)
        self._notify_waiters(self._poll_waiters.get(target_endpoint_id, []))
        return offer_id, self.is_host_listening(target_endpoint_id, now)

    def _pop_host_offers(self, endpoint_id: str, now_mono: float | None = None) -> list[dict[str, Any]]:
        now = time.monotonic() if now_mono is None else now_mono
        self.prune_expired(now)
        q = self._host_queues.get(endpoint_id)
        if not q:
            return []
        out: list[dict[str, Any]] = []
        while q:
            oid = q.popleft()
            item = self._offers.get(oid)
            if item is not None and item["expires_mono"] > now:
                out.append(
                    {
                        "offer_id": item["offer_id"],
                        "client_endpoint_id": item["client_endpoint_id"],
                        "client_device_id": item["client_device_id"],
                        "stage": item["stage"],
                        "nonce": item["nonce"],
                        "nat_type": item["nat_type"],
                        "candidates": list(item["candidates"]),
                        "created_at_ms": item["created_at_ms"],
                    }
                )
        self._host_queues.pop(endpoint_id, None)
        return out

    async def poll_offers(self, endpoint_id: str, wait_ms: int) -> list[dict[str, Any]]:
        now = time.monotonic()
        self._host_last_poll[endpoint_id] = now
        self._ever_polled[endpoint_id] = now
        immediate = self._pop_host_offers(endpoint_id, now)
        if immediate or wait_ms <= 0:
            return immediate

        loop = asyncio.get_running_loop()
        ev = asyncio.Event()
        entry = (loop, ev)
        waiters = self._poll_waiters[endpoint_id]
        waiters.append(entry)
        try:
            try:
                await asyncio.wait_for(ev.wait(), timeout=wait_ms / 1000.0)
            except asyncio.TimeoutError:
                pass
            self._host_last_poll[endpoint_id] = time.monotonic()
            return self._pop_host_offers(endpoint_id)
        finally:
            try:
                waiters.remove(entry)
            except ValueError:
                pass
            if not waiters:
                self._poll_waiters.pop(endpoint_id, None)

    def submit_answer(
        self,
        *,
        offer_id: str,
        host_endpoint_id: str,
        stage: int,
        nat_type: str,
        cert_fingerprint: str,
        candidates: list[str],
        start_delay_ms: int,
        now_mono: float | None = None,
    ) -> dict[str, Any]:
        now = time.monotonic() if now_mono is None else now_mono
        self.prune_expired(now)
        offer = self._offers.get(offer_id)
        if offer is None:
            raise HTTPException(status_code=404, detail="punch offer not found or expired")
        if offer["target_endpoint_id"] != host_endpoint_id:
            raise HTTPException(status_code=403, detail="host_endpoint_id mismatch")
        if int(offer["stage"]) != int(stage):
            raise HTTPException(status_code=400, detail="stage mismatch")
        answer = {
            "offer_id": offer_id,
            "host_endpoint_id": host_endpoint_id,
            "stage": stage,
            "nat_type": nat_type,
            "cert_fingerprint": cert_fingerprint,
            "candidates": candidates,
            "start_delay_ms": start_delay_ms,
            "answered_at_ms": _now_ms(),
        }
        self._answers[offer_id] = answer
        self._notify_waiters(self._answer_waiters.get(offer_id, []))
        return answer

    async def wait_answer(self, offer_id: str, client_endpoint_id: str, wait_ms: int) -> dict[str, Any] | None:
        self.prune_expired()
        offer = self._offers.get(offer_id)
        if offer is None:
            raise HTTPException(status_code=404, detail="punch offer not found or expired")
        if offer["client_endpoint_id"] != client_endpoint_id:
            raise HTTPException(status_code=403, detail="client_endpoint_id mismatch")

        existing = self._answers.get(offer_id)
        if existing is not None or wait_ms <= 0:
            return existing

        loop = asyncio.get_running_loop()
        ev = asyncio.Event()
        entry = (loop, ev)
        waiters = self._answer_waiters[offer_id]
        waiters.append(entry)
        try:
            try:
                await asyncio.wait_for(ev.wait(), timeout=wait_ms / 1000.0)
            except asyncio.TimeoutError:
                pass
            return self._answers.get(offer_id)
        finally:
            try:
                waiters.remove(entry)
            except ValueError:
                pass
            if not waiters:
                self._answer_waiters.pop(offer_id, None)


_punch_store = PunchRendezvousStore()


def get_punch_store() -> PunchRendezvousStore:
    return _punch_store


def set_punch_store_for_tests(store: PunchRendezvousStore) -> None:
    global _punch_store
    _punch_store = store


app.include_router(push.router(push.get_push_store, get_store))


def _resolution(request: Request, record: dict) -> JSONResponse:
    return JSONResponse(_row_to_resolve(record, _now_ms()), status_code=200,
                        headers={"Cache-Control": "no-store"})


def _now_ms() -> int:
    return int(time.time() * 1000)


def _normalize_code(raw: str) -> str:
    return re.sub(r"\D+", "", raw or "")


def _is_hex_len(value: str, length: int) -> bool:
    if len(value) != length:
        return False
    try:
        bytes.fromhex(value)
        return True
    except ValueError:
        return False


def _client_ip(request: Request) -> str:
    cf = (request.headers.get("CF-Connecting-IP") or "").strip()
    if cf:
        return cf
    x_real = (request.headers.get("X-Real-IP") or "").strip()
    if x_real:
        return x_real
    return request.client.host if request.client else "unknown"


def _is_record_online(record: dict[str, Any], now_ms: int) -> bool:
    if bool(record.get("is_offline", 0)):
        return False
    updated_at_ms = int(record["updated_at_ms"])
    if (now_ms - updated_at_ms) > ONLINE_WINDOW_MS:
        return False
    ep = str(record.get("endpoint_id") or "").strip().lower()
    if ep:
        pstore = get_punch_store()
        # Modern hosts continuously maintain an 18s /v1/punch/poll long-poll.
        # Once an endpoint has entered the punch-poll loop, if it stops polling
        # for > PUNCH_HOST_RECENT_POLL_SEC (25s), treat it as offline immediately
        # instead of lingering as "online" for the full registration TTL.
        if pstore.has_ever_polled(ep) and not pstore.is_host_listening(ep):
            return False
    return True


def _row_to_resolve(record: dict[str, Any], now_ms: int) -> dict[str, Any]:
    updated_at_ms = int(record["updated_at_ms"])
    online = _is_record_online(record, now_ms)
    return {
        "found": True,
        "device_code": record["device_code"],
        "device_id": record["device_id"],
        "device_name": record["device_name"],
        "endpoint_id": record["endpoint_id"],
        "ticket": record["ticket"],
        "updated_at_ms": updated_at_ms,
        "online": online,
        "error": "",
        "message": "",
    }


def _verify_pin_proof(stored_proof: str, supplied_proof: str) -> bool:
    """When host registered without pin_proof_hex (legacy host), allow resolve and let QUIC Hello check PIN."""
    clean_stored = (stored_proof or "").strip().lower()
    if not clean_stored:
        return True
    clean_supplied = (supplied_proof or "").strip().lower()
    if not _is_hex_len(clean_supplied, 64):
        return False
    return hmac.compare_digest(clean_stored, clean_supplied)


class CoordRegisterReq(BaseModel):
    device_code: str
    device_id: str
    device_name: str = ""
    endpoint_id: str
    pubkey_hex: str
    pin_proof_hex: str = ""
    ticket: str
    timestamp_ms: int
    signature_hex: str


class CoordUnregisterReq(BaseModel):
    device_code: str
    endpoint_id: str
    pubkey_hex: str
    timestamp_ms: int
    signature_hex: str


class BatchProbeQueryItem(BaseModel):
    id: str
    endpoint_id: str = ""
    device_code: str = ""
    pin_proof_hex: str = ""


class CoordResolveBatchReq(BaseModel):
    queries: list[BatchProbeQueryItem] = Field(default_factory=list)


class PunchOfferReq(BaseModel):
    target_endpoint_id: str
    client_endpoint_id: str
    client_device_id: str = ""
    stage: int = 1
    nonce: str
    nat_type: str = "unknown"
    candidates: list[str] = Field(default_factory=list)
    timestamp_ms: int
    signature_hex: str


class PunchAnswerReq(BaseModel):
    offer_id: str
    host_endpoint_id: str
    stage: int = 1
    nat_type: str = "unknown"
    cert_fingerprint: str = ""
    candidates: list[str] = Field(default_factory=list)
    start_delay_ms: int = 40
    timestamp_ms: int
    signature_hex: str


def _verify_ed25519_sig(pubkey_hex: str, signature_hex: str, msg: bytes) -> None:
    if not _is_hex_len(pubkey_hex, 64) or not _is_hex_len(signature_hex, 128):
        raise HTTPException(status_code=400, detail="invalid key or signature format")
    try:
        vk = Ed25519PublicKey.from_public_bytes(bytes.fromhex(pubkey_hex))
        vk.verify(bytes.fromhex(signature_hex), msg)
    except (InvalidSignature, ValueError):
        raise HTTPException(status_code=401, detail="invalid signature")


def _normalize_punch_candidates(raw_list: list[str]) -> list[str]:
    cleaned: list[str] = []
    seen: set[str] = set()
    for raw in raw_list[:PUNCH_MAX_CANDIDATES]:
        s = (raw or "").strip()
        if not s or len(s) > 80 or "," in s or any(ch.isspace() for ch in s):
            raise HTTPException(status_code=400, detail="invalid candidate address")
        if s.startswith("["):
            if "]:" not in s:
                raise HTTPException(status_code=400, detail="invalid ipv6 candidate")
            host_part, port_part = s[1:].rsplit("]:", 1)
        else:
            if ":" not in s:
                raise HTTPException(status_code=400, detail="invalid ipv4 candidate")
            host_part, port_part = s.rsplit(":", 1)
        try:
            ip = ipaddress.ip_address(host_part)
            port = int(port_part)
        except ValueError:
            raise HTTPException(status_code=400, detail="invalid candidate ip or port")
        if port < 1 or port > 65535 or ip.is_unspecified or ip.is_multicast:
            raise HTTPException(status_code=400, detail="invalid candidate port or address")
        if s not in seen:
            seen.add(s)
            cleaned.append(s)
    return cleaned


def _normalize_nat_type(raw: str) -> str:
    val = (raw or "").strip().lower()
    return val if val in VALID_NAT_TYPES else "unknown"


@app.get("/health")
def health() -> dict[str, bool]:
    return {"ok": True}


def _load_public_endpoints() -> dict[str, Any]:
    coord_url = os.environ.get("COORD_PUBLIC_URL", "").strip().rstrip("/")
    relay_env = os.environ.get("RELAY_PUBLIC_URLS", "").strip()
    relay_urls = [r.strip().rstrip("/") for r in relay_env.split(",") if r.strip()] if relay_env else []
    domains_env = os.environ.get("COORD_DIRECT_DOMAINS", "").strip()
    direct_domains = [d.strip() for d in domains_env.split(",") if d.strip()] if domains_env else []

    return {
        "coord_url": coord_url,
        "relay_urls": relay_urls,
        "enable_public_fallback": False,
        "direct_domains": direct_domains,
    }


PUBLIC_ENDPOINTS = _load_public_endpoints()


@app.get("/v1/bootstrap")
def get_bootstrap() -> dict[str, Any]:
    """Advertise active coordinator & relay pool endpoints without exposing relay tokens."""
    return {
        "ok": True,
        **PUBLIC_ENDPOINTS,
        "updated_at_ms": _now_ms(),
    }


@app.post("/v1/register")
def register_device(req: CoordRegisterReq) -> dict[str, Any]:
    code = _normalize_code(req.device_code)
    if len(code) != 9:
        raise HTTPException(status_code=400, detail="invalid device_code")

    now_ms = _now_ms()
    if abs(now_ms - int(req.timestamp_ms)) > MAX_CLOCK_SKEW_MS:
        raise HTTPException(status_code=400, detail="stale timestamp")

    pubkey_hex = req.pubkey_hex.strip().lower()
    endpoint_id = req.endpoint_id.strip().lower()
    signature_hex = req.signature_hex.strip().lower()
    pin_proof_hex = req.pin_proof_hex.strip().lower()

    if not _is_hex_len(pubkey_hex, 64) or not _is_hex_len(signature_hex, 128):
        raise HTTPException(status_code=400, detail="invalid key or signature format")
    if len(endpoint_id) == 64 and endpoint_id != pubkey_hex:
        raise HTTPException(status_code=400, detail="endpoint_id mismatch")
    if pin_proof_hex and not _is_hex_len(pin_proof_hex, 64):
        raise HTTPException(status_code=400, detail="invalid pin_proof_hex")
    if not req.ticket.strip() or len(req.ticket) > 8192:
        raise HTTPException(status_code=400, detail="invalid ticket")

    if pin_proof_hex:
        msg = f"openuu-coord-v2:{code}:{req.endpoint_id}:{req.ticket}:{req.timestamp_ms}:{pin_proof_hex}".encode()
    else:
        msg = f"openuu-coord-v1:{code}:{req.endpoint_id}:{req.ticket}:{req.timestamp_ms}".encode()

    try:
        vk = Ed25519PublicKey.from_public_bytes(bytes.fromhex(pubkey_hex))
        vk.verify(bytes.fromhex(signature_hex), msg)
    except (InvalidSignature, ValueError):
        raise HTTPException(status_code=401, detail="invalid signature")

    store = get_store()
    store.upsert_device(
        code=code,
        device_id=req.device_id[:128],
        device_name=req.device_name[:128],
        endpoint_id=endpoint_id,
        pubkey_hex=pubkey_hex,
        pin_proof_hex=pin_proof_hex,
        ticket=req.ticket,
        now_ms=now_ms,
        client_timestamp_ms=int(req.timestamp_ms),
    )

    return {"ok": True, "assigned_code": code, "message": "ok"}


@app.post("/v1/unregister")
def unregister_device(req: CoordUnregisterReq) -> dict[str, Any]:
    code = _normalize_code(req.device_code)
    if len(code) != 9:
        raise HTTPException(status_code=400, detail="invalid device_code")

    now_ms = _now_ms()
    if abs(now_ms - int(req.timestamp_ms)) > MAX_CLOCK_SKEW_MS:
        raise HTTPException(status_code=400, detail="stale timestamp")

    pubkey_hex = req.pubkey_hex.strip().lower()
    endpoint_id = req.endpoint_id.strip().lower()
    signature_hex = req.signature_hex.strip().lower()

    if not _is_hex_len(pubkey_hex, 64) or not _is_hex_len(signature_hex, 128):
        raise HTTPException(status_code=400, detail="invalid key or signature format")
    if len(endpoint_id) == 64 and endpoint_id != pubkey_hex:
        raise HTTPException(status_code=400, detail="endpoint_id mismatch")

    msg = f"openuu-coord-unregister-v1:{code}:{req.endpoint_id}:{req.timestamp_ms}".encode("utf-8")
    _verify_ed25519_sig(pubkey_hex, signature_hex, msg)

    applied = get_store().mark_offline(
        code=code,
        endpoint_id=endpoint_id,
        pubkey_hex=pubkey_hex,
        client_timestamp_ms=int(req.timestamp_ms),
    )
    if applied:
        get_punch_store().mark_host_offline(endpoint_id)
    return {"ok": True, "offline": bool(applied)}


@app.get("/v1/resolve/{raw_code}")
def resolve_code(
    raw_code: str,
    request: Request,
    x_openuu_pin_proof: str = Header(default=""),
) -> JSONResponse:
    store = get_store()
    ip = _client_ip(request)
    code = _normalize_code(raw_code)

    if store.check_and_record_burst(ip) or store.is_rate_limited(ip, code):
        return JSONResponse({"found": False, "error": "rate_limited"}, status_code=429)

    supplied_proof = x_openuu_pin_proof.strip().lower()
    if len(code) != 9:
        if store.record_miss(ip, ""):
            return JSONResponse({"found": False, "error": "rate_limited"}, status_code=429)
        return JSONResponse({"found": False}, status_code=404)

    record = store.get_by_code(code)
    if record is None or not _verify_pin_proof(record.get("pin_proof_hex", ""), supplied_proof):
        if store.record_miss(ip, code):
            return JSONResponse({"found": False, "error": "rate_limited"}, status_code=429)
        return JSONResponse({"found": False}, status_code=404)

    return _resolution(request, record)


@app.get("/v1/resolve-endpoint/{raw_endpoint_id}")
def resolve_endpoint(raw_endpoint_id: str, request: Request) -> JSONResponse:
    ep = (raw_endpoint_id or "").strip().lower()
    if not _is_hex_len(ep, 64):
        return JSONResponse({"found": False}, status_code=404)

    record = get_store().get_by_endpoint(ep)
    if record is None:
        return JSONResponse({"found": False}, status_code=404)
    return _resolution(request, record)


@app.post("/v1/resolve-batch")
def resolve_batch(req: CoordResolveBatchReq, request: Request) -> JSONResponse:
    store = get_store()
    ip = _client_ip(request)
    if store.check_and_record_burst(ip) or store.is_rate_limited(ip):
        return JSONResponse({"items": [], "error": "rate_limited"}, status_code=429)

    now_ms = _now_ms()
    items: list[dict[str, Any]] = []
    for q in req.queries[:MAX_BATCH]:
        record = None
        ep = q.endpoint_id.strip().lower()
        code = _normalize_code(q.device_code)
        proof = q.pin_proof_hex.strip().lower()

        if _is_hex_len(ep, 64):
            record = store.get_by_endpoint(ep)
        elif len(code) == 9:
            if store.is_rate_limited(ip, code):
                return JSONResponse({"items": [], "error": "rate_limited"}, status_code=429)
            cand = store.get_by_code(code)
            if cand is not None and _verify_pin_proof(cand.get("pin_proof_hex", ""), proof):
                record = cand
            else:
                if store.record_miss(ip, code):
                    return JSONResponse({"items": [], "error": "rate_limited"}, status_code=429)

        if record is not None:
            online = _is_record_online(record, now_ms)
            items.append(
                {
                    "id": q.id,
                    "found": True,
                    "online": online,
                    "device_name": record["device_name"],
                    "device_id": record["device_id"],
                }
            )
        else:
            items.append(
                {
                    "id": q.id,
                    "found": False,
                    "online": False,
                    "device_name": "",
                    "device_id": "",
                }
            )

    return JSONResponse({"items": items}, status_code=200)


@app.post("/v1/punch/offer")
async def punch_offer(req: PunchOfferReq, request: Request) -> JSONResponse:
    now_ms = _now_ms()
    if abs(now_ms - int(req.timestamp_ms)) > MAX_CLOCK_SKEW_MS:
        raise HTTPException(status_code=400, detail="stale timestamp")

    target_ep = req.target_endpoint_id.strip().lower()
    client_ep = req.client_endpoint_id.strip().lower()
    sig_hex = req.signature_hex.strip().lower()
    nonce = req.nonce.strip().lower()
    stage = int(req.stage)
    nat_type = _normalize_nat_type(req.nat_type)

    if not _is_hex_len(target_ep, 64) or not _is_hex_len(client_ep, 64):
        raise HTTPException(status_code=400, detail="invalid endpoint_id")
    if stage not in (1, 2):
        raise HTTPException(status_code=400, detail="invalid punch stage")
    if len(nonce) < 16 or len(nonce) > 64 or not _is_hex_len(nonce, len(nonce)):
        raise HTTPException(status_code=400, detail="invalid nonce")

    candidates = _normalize_punch_candidates(req.candidates)
    if not candidates:
        raise HTTPException(status_code=400, detail="candidates required")

    msg = (
        f"openuu-punch-offer-v1:{target_ep}:{client_ep}:{stage}:{nonce}:{nat_type}:"
        f"{int(req.timestamp_ms)}:{','.join(candidates)}"
    ).encode("utf-8")
    _verify_ed25519_sig(client_ep, sig_hex, msg)

    pstore = get_punch_store()
    ip = _client_ip(request)
    if pstore.check_offer_rate_limit(ip, target_ep):
        return JSONResponse({"ok": False, "error": "rate_limited"}, status_code=429)

    offer_id, host_listening = pstore.create_offer(
        target_endpoint_id=target_ep,
        client_endpoint_id=client_ep,
        client_device_id=req.client_device_id.strip()[:128],
        stage=stage,
        nonce=nonce,
        nat_type=nat_type,
        candidates=candidates,
    )
    if not host_listening and pstore.has_ever_polled(target_ep):
        get_store().mark_endpoint_stale_offline(target_ep)
    return JSONResponse(
        {
            "ok": True,
            "offer_id": offer_id,
            "host_listening": host_listening,
            "ttl_sec": int(pstore.offer_ttl_sec),
        },
        status_code=200,
        headers={"Cache-Control": "no-store"},
    )


@app.get("/v1/punch/poll/{raw_endpoint_id}")
async def punch_poll(
    raw_endpoint_id: str,
    request: Request,
    ts: int = Query(...),
    sig: str = Query(...),
    wait_ms: int = Query(default=15_000),
) -> JSONResponse:
    now_ms = _now_ms()
    if abs(now_ms - int(ts)) > MAX_CLOCK_SKEW_MS:
        raise HTTPException(status_code=400, detail="stale timestamp")

    ep = (raw_endpoint_id or "").strip().lower()
    sig_hex = (sig or "").strip().lower()
    if not _is_hex_len(ep, 64):
        raise HTTPException(status_code=400, detail="invalid endpoint_id")

    msg = f"openuu-punch-poll-v1:{ep}:{int(ts)}".encode("utf-8")
    _verify_ed25519_sig(ep, sig_hex, msg)

    pstore = get_punch_store()
    ip = _client_ip(request)
    if pstore.check_poll_rate_limit(ip):
        return JSONResponse({"ok": False, "error": "rate_limited", "offers": []}, status_code=429)

    clamped_wait = max(0, min(int(wait_ms), PUNCH_POLL_MAX_WAIT_MS))
    offers = await pstore.poll_offers(ep, clamped_wait)
    return JSONResponse(
        {"ok": True, "offers": offers},
        status_code=200,
        headers={"Cache-Control": "no-store"},
    )


@app.post("/v1/punch/answer")
async def punch_answer(req: PunchAnswerReq) -> JSONResponse:
    now_ms = _now_ms()
    if abs(now_ms - int(req.timestamp_ms)) > MAX_CLOCK_SKEW_MS:
        raise HTTPException(status_code=400, detail="stale timestamp")

    offer_id = req.offer_id.strip().lower()
    host_ep = req.host_endpoint_id.strip().lower()
    sig_hex = req.signature_hex.strip().lower()
    stage = int(req.stage)
    nat_type = _normalize_nat_type(req.nat_type)
    cert_fp = req.cert_fingerprint.strip().lower()
    start_delay_ms = max(0, min(int(req.start_delay_ms), 500))

    if not _is_hex_len(offer_id, 24) or not _is_hex_len(host_ep, 64):
        raise HTTPException(status_code=400, detail="invalid offer_id or host_endpoint_id")
    if stage not in (1, 2):
        raise HTTPException(status_code=400, detail="invalid punch stage")
    if cert_fp and (len(cert_fp) > 128 or any(ch not in "0123456789abcdef:" for ch in cert_fp)):
        raise HTTPException(status_code=400, detail="invalid cert_fingerprint")

    candidates = _normalize_punch_candidates(req.candidates)
    if not candidates:
        raise HTTPException(status_code=400, detail="candidates required")

    msg = (
        f"openuu-punch-answer-v1:{offer_id}:{host_ep}:{stage}:{nat_type}:{cert_fp}:"
        f"{start_delay_ms}:{int(req.timestamp_ms)}:{','.join(candidates)}"
    ).encode("utf-8")
    _verify_ed25519_sig(host_ep, sig_hex, msg)

    pstore = get_punch_store()
    pstore.submit_answer(
        offer_id=offer_id,
        host_endpoint_id=host_ep,
        stage=stage,
        nat_type=nat_type,
        cert_fingerprint=cert_fp,
        candidates=candidates,
        start_delay_ms=start_delay_ms,
    )
    return JSONResponse({"ok": True, "offer_id": offer_id}, status_code=200, headers={"Cache-Control": "no-store"})


@app.get("/v1/punch/answer/{raw_offer_id}")
async def punch_wait_answer(
    raw_offer_id: str,
    client: str = Query(...),
    ts: int = Query(...),
    sig: str = Query(...),
    wait_ms: int = Query(default=4_000),
) -> JSONResponse:
    now_ms = _now_ms()
    if abs(now_ms - int(ts)) > MAX_CLOCK_SKEW_MS:
        raise HTTPException(status_code=400, detail="stale timestamp")

    offer_id = (raw_offer_id or "").strip().lower()
    client_ep = (client or "").strip().lower()
    sig_hex = (sig or "").strip().lower()
    if not _is_hex_len(offer_id, 24) or not _is_hex_len(client_ep, 64):
        raise HTTPException(status_code=400, detail="invalid offer_id or client")

    msg = f"openuu-punch-wait-v1:{offer_id}:{client_ep}:{int(ts)}".encode("utf-8")
    _verify_ed25519_sig(client_ep, sig_hex, msg)

    clamped_wait = max(0, min(int(wait_ms), PUNCH_ANSWER_MAX_WAIT_MS))
    answer = await get_punch_store().wait_answer(offer_id, client_ep, clamped_wait)
    return JSONResponse(
        {"ok": True, "found": answer is not None, "answer": answer},
        status_code=200,
        headers={"Cache-Control": "no-store"},
    )
