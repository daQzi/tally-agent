#!/usr/bin/env python3
"""Pure-Python RFC 8032 Ed25519 signer/verifier compatible with Sparkle 2 `sparkle:edSignature`.

No third-party Python packages required (runs identically on macOS and Linux CI).
Supports both 32-byte raw seed Base64 keys and 64-byte Sparkle `(seed || pub)` Base64 keys.
"""

from __future__ import annotations

import argparse
import base64
import hashlib
import os
import secrets
import sys
from pathlib import Path

# Ed25519 curve constants (RFC 8032 Section 5.1)
P = (1 << 255) - 19
L = (1 << 252) + 27742317777372353535851937790883648493
D = (-121665 * pow(121666, P - 2, P)) % P
I_CONST = pow(2, (P - 1) // 4, P)

By = (4 * pow(5, P - 2, P)) % P


def _inv(x: int) -> int:
    return pow(x % P, P - 2, P)


def _xrecover(y: int) -> int:
    xx = (y * y - 1) * _inv(D * y * y + 1) % P
    x = pow(xx, (P + 3) // 8, P)
    if (x * x - xx) % P != 0:
        x = (x * I_CONST) % P
    if x % 2 != 0:
        x = P - x
    return x


Bx = _xrecover(By)
G = (Bx % P, By % P, 1, (Bx * By) % P)


def _point_add(p1: tuple[int, int, int, int], p2: tuple[int, int, int, int]) -> tuple[int, int, int, int]:
    x1, y1, z1, t1 = p1
    x2, y2, z2, t2 = p2
    a = ((y1 - x1) * (y2 - x2)) % P
    b = ((y1 + x1) * (y2 + x2)) % P
    c = (t1 * 2 * D * t2) % P
    d = (z1 * 2 * z2) % P
    e = (b - a) % P
    f = (d - c) % P
    g = (d + c) % P
    h = (b + a) % P
    return ((e * f) % P, (g * h) % P, (f * g) % P, (e * h) % P)


def _point_mul(s: int, pt: tuple[int, int, int, int]) -> tuple[int, int, int, int]:
    q = (0, 1, 1, 0)
    while s > 0:
        if s & 1:
            q = _point_add(q, pt)
        pt = _point_add(pt, pt)
        s >>= 1
    return q


def _encode_point(pt: tuple[int, int, int, int]) -> bytes:
    x, y, z, _ = pt
    zi = _inv(z)
    xp = (x * zi) % P
    yp = (y * zi) % P
    return (yp | ((xp & 1) << 255)).to_bytes(32, "little")


def _decode_point(raw: bytes) -> tuple[int, int, int, int]:
    if len(raw) != 32:
        raise ValueError("Invalid Ed25519 public key length")
    y = int.from_bytes(raw, "little")
    sign = y >> 255
    y &= (1 << 255) - 1
    if y >= P:
        raise ValueError("Invalid Ed25519 point y >= p")
    x = _xrecover(y)
    if (x & 1) != sign:
        x = P - x
    pt = (x, y, 1, (x * y) % P)
    return pt


def _expand_seed(seed: bytes) -> tuple[int, bytes, bytes]:
    if len(seed) != 32:
        raise ValueError(f"Expected 32-byte Ed25519 seed, got {len(seed)} bytes")
    h = hashlib.sha512(seed).digest()
    a_bytes = bytearray(h[:32])
    a_bytes[0] &= 248
    a_bytes[31] &= 127
    a_bytes[31] |= 64
    a = int.from_bytes(a_bytes, "little")
    prefix = h[32:]
    pub = _encode_point(_point_mul(a, G))
    return a, prefix, pub


def sign_bytes(seed: bytes, data: bytes) -> bytes:
    a, prefix, pub = _expand_seed(seed)
    r = int.from_bytes(hashlib.sha512(prefix + data).digest(), "little") % L
    R = _encode_point(_point_mul(r, G))
    k = int.from_bytes(hashlib.sha512(R + pub + data).digest(), "little") % L
    S = (r + k * a) % L
    return R + S.to_bytes(32, "little")


def verify_bytes(pub: bytes, data: bytes, sig: bytes) -> bool:
    if len(pub) != 32 or len(sig) != 64:
        return False
    R_bytes = sig[:32]
    S = int.from_bytes(sig[32:], "little")
    if S >= L:
        return False
    try:
        A = _decode_point(pub)
        R = _decode_point(R_bytes)
    except ValueError:
        return False
    k = int.from_bytes(hashlib.sha512(R_bytes + pub + data).digest(), "little") % L
    lhs = _point_mul(S, G)
    rhs = _point_add(R, _point_mul(k, A))
    return _encode_point(lhs) == _encode_point(rhs)


def load_seed(spec: str) -> bytes:
    path = Path(spec).expanduser()
    raw_b64 = path.read_text(encoding="utf-8").strip() if path.is_file() else spec.strip()
    decoded = base64.b64decode(raw_b64, validate=True)
    if len(decoded) == 32:
        return decoded
    if len(decoded) == 64:
        # Sparkle generate_keys export format: (32B seed || 32B public key) or (scalar||...)
        seed = decoded[:32]
        return seed
    raise ValueError(f"Unsupported Ed25519 private key length ({len(decoded)} bytes; expected 32 or 64)")


def cmd_keygen(path_str: str, force: bool) -> int:
    path = Path(path_str).expanduser()
    path.parent.mkdir(parents=True, exist_ok=True)
    if path.exists() and not force:
        seed = load_seed(str(path))
        _, _, pub = _expand_seed(seed)
        print(base64.b64encode(pub).decode("ascii"))
        return 0
    seed = secrets.token_bytes(32)
    _, _, pub = _expand_seed(seed)
    path.write_text(base64.b64encode(seed).decode("ascii") + "\n", encoding="utf-8")
    os.chmod(path, 0o600)
    print(base64.b64encode(pub).decode("ascii"))
    return 0


def cmd_pubkey(spec: str) -> int:
    seed = load_seed(spec)
    _, _, pub = _expand_seed(seed)
    print(base64.b64encode(pub).decode("ascii"))
    return 0


def cmd_sign(spec: str, archive_path: str) -> int:
    seed = load_seed(spec)
    _, _, pub = _expand_seed(seed)
    data = Path(archive_path).expanduser().read_bytes()
    sig = sign_bytes(seed, data)
    if not verify_bytes(pub, data, sig):
        raise RuntimeError("Ed25519 self-verification failed!")
    print(base64.b64encode(sig).decode("ascii"))
    return 0


def cmd_verify(pub_b64: str, archive_path: str, sig_b64: str) -> int:
    pub = base64.b64decode(pub_b64.strip(), validate=True)
    sig = base64.b64decode(sig_b64.strip(), validate=True)
    data = Path(archive_path).expanduser().read_bytes()
    if verify_bytes(pub, data, sig):
        print("OK")
        return 0
    print("INVALID", file=sys.stderr)
    return 1


def main() -> int:
    parser = argparse.ArgumentParser(description="Sparkle 2 Ed25519 keygen & archive signer")
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_gen = sub.add_parser("keygen")
    p_gen.add_argument("private_key_path")
    p_gen.add_argument("--force", action="store_true")

    p_pub = sub.add_parser("pubkey")
    p_pub.add_argument("private_key_spec")

    p_sign = sub.add_parser("sign")
    p_sign.add_argument("private_key_spec")
    p_sign.add_argument("archive_file")

    p_ver = sub.add_parser("verify")
    p_ver.add_argument("public_key_b64")
    p_ver.add_argument("archive_file")
    p_ver.add_argument("sig_b64")

    args = parser.parse_args()
    if args.cmd == "keygen":
        return cmd_keygen(args.private_key_path, args.force)
    if args.cmd == "pubkey":
        return cmd_pubkey(args.private_key_spec)
    if args.cmd == "sign":
        return cmd_sign(args.private_key_spec, args.archive_file)
    if args.cmd == "verify":
        return cmd_verify(args.public_key_b64, args.archive_file, args.sig_b64)
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
