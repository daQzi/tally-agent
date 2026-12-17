import hmac
import json
import os
import re
import sqlite3
import threading
import time
from collections import defaultdict, deque
from pathlib import Path
from typing import Any

from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey
from fastapi import FastAPI, Header, HTTPException, Request
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import JSONResponse
from pydantic import BaseModel, Field

if __package__:
    from . import push
else:
    import push

DB_PATH = os.environ.get("COORD_DB_PATH", "/data/coord.sqlite")
MAX_CLOCK_SKEW_MS = 300_000
ONLINE_WINDOW_MS = 180_000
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
                updated_at_ms INTEGER NOT NULL
            );
            """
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
    ) -> bool:
        """Upsert device registration; returns True if persisted to SQLite, False if heartbeat-throttled in RAM."""
        fingerprint = (device_id, device_name, endpoint_id, pubkey_hex, pin_proof_hex, ticket)
        with self._db_lock:
            cached = self._live_cache.get(code)
            if cached is not None:
                owner = str(cached["pubkey_hex"]).lower()
                age_ms = now_ms - int(cached["updated_at_ms"])
                if owner != pubkey_hex and age_ms <= OWNERSHIP_TTL_MS:
                    raise HTTPException(status_code=403, detail="device_code owned by another key")
                if (
                    cached["fingerprint"] == fingerprint
                    and (now_ms - int(cached["last_db_write_ms"])) < self.heartbeat_db_interval_ms
                ):
                    cached["updated_at_ms"] = now_ms
                    return False

            existing = self._conn.execute(
                "SELECT pubkey_hex, updated_at_ms FROM devices WHERE device_code = ?",
                (code,),
            ).fetchone()
            if existing is not None:
                owner = str(existing["pubkey_hex"]).lower()
                effective_updated = int(existing["updated_at_ms"])
                if cached is not None:
                    effective_updated = max(effective_updated, int(cached["updated_at_ms"]))
                if owner != pubkey_hex and (now_ms - effective_updated) <= OWNERSHIP_TTL_MS:
                    raise HTTPException(status_code=403, detail="device_code owned by another key")

            self._conn.execute(
                """
                INSERT INTO devices (
                    device_code, device_id, device_name, endpoint_id, pubkey_hex, pin_proof_hex, ticket, updated_at_ms
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(device_code) DO UPDATE SET
                    device_id = excluded.device_id,
                    device_name = excluded.device_name,
                    endpoint_id = excluded.endpoint_id,
                    pubkey_hex = excluded.pubkey_hex,
                    pin_proof_hex = excluded.pin_proof_hex,
                    ticket = excluded.ticket,
                    updated_at_ms = excluded.updated_at_ms
                """,
                (code, device_id, device_name, endpoint_id, pubkey_hex, pin_proof_hex, ticket, now_ms),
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
                "last_db_write_ms": now_ms,
                "fingerprint": fingerprint,
            }
            return True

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


def _row_to_resolve(record: dict[str, Any], now_ms: int) -> dict[str, Any]:
    updated_at_ms = int(record["updated_at_ms"])
    return {
        "found": True,
        "device_code": record["device_code"],
        "device_id": record["device_id"],
        "device_name": record["device_name"],
        "endpoint_id": record["endpoint_id"],
        "ticket": record["ticket"],
        "updated_at_ms": updated_at_ms,
        "online": (now_ms - updated_at_ms) <= ONLINE_WINDOW_MS,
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


class BatchProbeQueryItem(BaseModel):
    id: str
    endpoint_id: str = ""
    device_code: str = ""
    pin_proof_hex: str = ""


class CoordResolveBatchReq(BaseModel):
    queries: list[BatchProbeQueryItem] = Field(default_factory=list)


@app.get("/health")
def health() -> dict[str, bool]:
    return {"ok": True}


def _load_public_endpoints() -> dict[str, Any]:
    config: dict[str, Any] = {
        "coord_url": "",
        "relay_url": "",
        "direct_domains": [],
    }
    path = Path(__file__).with_name("default_endpoints.json")
    if not path.exists():
        path = Path(__file__).resolve().parents[2] / "shared/network/default_endpoints.json"
    if path.exists():
        config.update(json.loads(path.read_text(encoding="utf-8")))

    coord_url = os.environ.get("COORD_PUBLIC_URL", config.get("coord_url", "")).strip().rstrip("/")
    relay_env = os.environ.get("RELAY_PUBLIC_URLS", "").strip()
    if relay_env:
        relay_urls = [r.strip().rstrip("/") for r in relay_env.split(",") if r.strip()]
    else:
        fallback_relay = str(config.get("relay_url", "")).strip().rstrip("/")
        relay_urls = [fallback_relay] if fallback_relay else []

    domains_env = os.environ.get("COORD_DIRECT_DOMAINS", "").strip()
    if domains_env:
        direct_domains = [d.strip() for d in domains_env.split(",") if d.strip()]
    else:
        direct_domains = list(config.get("direct_domains") or [])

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
    )

    return {"ok": True, "assigned_code": code, "message": "ok"}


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
            updated_at_ms = int(record["updated_at_ms"])
            items.append(
                {
                    "id": q.id,
                    "found": True,
                    "online": (now_ms - updated_at_ms) <= ONLINE_WINDOW_MS,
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
