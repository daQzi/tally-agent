#!/usr/bin/env python3
"""Single-source endpoint resolver, Meeting bundle generator, and repo hygiene gate."""
from __future__ import annotations

import argparse
import json
import os
import plistlib
import re
import subprocess
import sys
from pathlib import Path
from typing import Any
from urllib.parse import urlsplit

ROOT_DIR = Path(__file__).resolve().parents[1]
NETWORK_DIR = ROOT_DIR / "shared" / "network"
DEFAULT_ENDPOINTS_PATH = NETWORK_DIR / "default_endpoints.json"
LOCAL_ENDPOINTS_PATH = NETWORK_DIR / "default_endpoints.local.json"
MACOS_AGENT_INFO_PLIST = ROOT_DIR / "products" / "tally-agent" / "macos" / "Resources" / "Info.plist"

FORBIDDEN_PROD_LITERALS = (
    "61.184.23.186",
    "1kb.ren",
    "api.code1024.cc",
)

SCAN_ROOTS = (
    "packages",
    "products",
    "shared",
    "third_party/openuu/crates/openuu-core/src",
    "server/coord",
)

EXCLUDED_DIRS = {
    ".git",
    ".build",
    "build",
    "target",
    "node_modules",
    ".gradle",
    ".cxx",
    "__pycache__",
    "Frameworks",
    "jniLibs-static",
    "Vendor",
    "obj",
    "bin",
    "Tests",
    "tests",
    "test",
    "androidTest",
}

TEXT_EXTENSIONS = {
    ".rs",
    ".swift",
    ".kt",
    ".kts",
    ".cs",
    ".xaml",
    ".cpp",
    ".cc",
    ".h",
    ".hpp",
    ".py",
    ".sh",
    ".ps1",
    ".json",
    ".plist",
    ".csproj",
    ".iss",
    ".xml",
    ".yml",
    ".yaml",
    ".toml",
    ".md",
}


def normalize_https_origin(raw: str) -> str:
    value = raw.strip()
    if not value:
        return ""
    parsed = urlsplit(value)
    if (
        parsed.scheme != "https"
        or not parsed.hostname
        or parsed.username is not None
        or parsed.password is not None
        or parsed.query
        or parsed.fragment
        or parsed.path not in ("", "/")
    ):
        raise ValueError(f"Expected bare HTTPS origin, got: {raw!r}")
    port = parsed.port
    host = f"[{parsed.hostname}]" if ":" in parsed.hostname else parsed.hostname
    if port is None or port == 443:
        return f"https://{host}"
    if port == 0:
        raise ValueError(f"Invalid port 0 in URL: {raw!r}")
    return f"https://{host}:{port}"


def normalize_https_url(raw: str) -> str:
    value = raw.strip()
    if not value:
        return ""
    parsed = urlsplit(value)
    if parsed.scheme != "https" or not parsed.hostname:
        raise ValueError(f"Expected HTTPS URL, got: {raw!r}")
    return value


def split_csv(raw: str) -> list[str]:
    return [item.strip() for item in re.split(r"[,;\s]+", raw) if item.strip()]


def sanitize_domain(raw: str) -> str:
    item = raw.strip().lower().rstrip(".")
    while item.startswith("*."):
        item = item[2:]
    return item


def _load_json(path: Path) -> dict[str, Any]:
    data = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(data, dict):
        raise ValueError(f"Expected JSON object in {path}")
    return data


def _resolve_ca_path(raw: str, repo_root: Path) -> Path | None:
    trimmed = raw.strip()
    if not trimmed:
        return None
    p = Path(trimmed)
    return p if p.is_absolute() else (repo_root / p).resolve()


def resolve_endpoints(
    repo_root: Path = ROOT_DIR,
    environ: dict[str, str] | None = None,
) -> tuple[dict[str, Any], Path | None]:
    env = os.environ if environ is None else environ
    default_path = repo_root / "shared" / "network" / "default_endpoints.json"
    local_path = repo_root / "shared" / "network" / "default_endpoints.local.json"

    base = _load_json(default_path)
    cfg: dict[str, Any] = {
        "cloud_url": str(base.get("cloud_url", "")).strip(),
        "cloud_entitlement_pubkey": str(base.get("cloud_entitlement_pubkey", "")).strip(),
        "coord_url": str(base.get("coord_url", "")).strip(),
        "relay_url": str(base.get("relay_url", "")).strip(),
        "relay_auth_token": str(base.get("relay_auth_token", "")).strip(),
        "pinned_ca_origins": list(base.get("pinned_ca_origins") or []),
        "direct_domains": list(base.get("direct_domains") or []),
        "custom_ca_pem_path": str(base.get("custom_ca_pem_path", "")).strip(),
        "releases": dict(base.get("releases") or {}),
    }

    ignore_local = env.get("TALLY_IGNORE_LOCAL_ENDPOINTS", "").strip() == "1"
    if not ignore_local and local_path.is_file():
        local = _load_json(local_path)
        for key in (
            "cloud_url",
            "cloud_entitlement_pubkey",
            "coord_url",
            "relay_url",
            "relay_auth_token",
            "custom_ca_pem_path",
        ):
            if key in local and local[key] is not None:
                cfg[key] = str(local[key]).strip()
        if "pinned_ca_origins" in local and isinstance(local["pinned_ca_origins"], list):
            cfg["pinned_ca_origins"] = [str(v).strip() for v in local["pinned_ca_origins"] if str(v).strip()]
        if "direct_domains" in local and isinstance(local["direct_domains"], list):
            cfg["direct_domains"] = [str(v).strip() for v in local["direct_domains"] if str(v).strip()]
        if "releases" in local and isinstance(local["releases"], dict):
            cfg["releases"].update({k: str(v).strip() for k, v in local["releases"].items() if v is not None})

    env_str_map = (
        ("TALLY_CLOUD_URL", "cloud_url"),
        ("TALLY_CLOUD_ENTITLEMENT_PUBKEY", "cloud_entitlement_pubkey"),
        ("TALLY_COORD_URL", "coord_url"),
        ("TALLY_RELAY_URL", "relay_url"),
        ("TALLY_RELAY_AUTH_TOKEN", "relay_auth_token"),
        ("TALLY_CUSTOM_CA_PEM", "custom_ca_pem_path"),
    )
    for env_key, cfg_key in env_str_map:
        val = env.get(env_key, "").strip()
        if val:
            cfg[cfg_key] = val

    if env.get("TALLY_PINNED_CA_ORIGINS", "").strip():
        cfg["pinned_ca_origins"] = split_csv(env["TALLY_PINNED_CA_ORIGINS"])
    if env.get("TALLY_DIRECT_DOMAINS", "").strip():
        cfg["direct_domains"] = split_csv(env["TALLY_DIRECT_DOMAINS"])

    rel_env_map = (
        ("TALLY_RELEASES_PAGE", "page_url"),
        ("TALLY_RELEASES_LIST_API", "list_api_url"),
        ("TALLY_LATEST_RELEASE_API", "latest_api_url"),
        ("TALLY_SU_FEED_URL", "sparkle_feed_url"),
    )
    for env_key, rel_key in rel_env_map:
        val = env.get(env_key, "").strip()
        if val:
            cfg["releases"][rel_key] = val

    cfg["cloud_url"] = normalize_https_origin(cfg["cloud_url"])
    cfg["coord_url"] = normalize_https_origin(cfg["coord_url"])
    if cfg["relay_url"]:
        relays = [normalize_https_origin(item) for item in split_csv(cfg["relay_url"])]
        cfg["relay_url"] = ",".join(relays)
    cfg["pinned_ca_origins"] = [
        normalize_https_origin(item) for item in cfg["pinned_ca_origins"] if item.strip()
    ]
    seen_domains: list[str] = []
    for raw_d in cfg["direct_domains"]:
        d = sanitize_domain(raw_d)
        if d and d not in seen_domains:
            seen_domains.append(d)
    cfg["direct_domains"] = seen_domains

    for rel_key in ("page_url", "list_api_url", "latest_api_url", "sparkle_feed_url"):
        val = str(cfg["releases"].get(rel_key, "")).strip()
        cfg["releases"][rel_key] = normalize_https_url(val) if val else ""

    ca_path = _resolve_ca_path(cfg.pop("custom_ca_pem_path", ""), repo_root)
    if ca_path is not None and not ca_path.is_file():
        raise FileNotFoundError(f"Configured custom CA PEM file does not exist: {ca_path}")

    if ca_path is not None and not cfg["pinned_ca_origins"]:
        derived: list[str] = []
        candidates = [cfg["cloud_url"], cfg["coord_url"], *split_csv(cfg["relay_url"])]
        for item in candidates:
            if item and item not in derived:
                derived.append(item)
        cfg["pinned_ca_origins"] = derived

    return cfg, ca_path


def _is_test_file(path: Path) -> bool:
    name = path.name
    if (
        name.startswith("test_")
        or name.endswith("_test.rs")
        or name.endswith("Tests.swift")
        or name.endswith("Test.kt")
        or name.endswith("Tests.cs")
        or name == "default_endpoints.local.json"
        or name == "default_endpoints.local.example.json"
        or name.endswith(".md")
    ):
        return True
    return False


def _strip_rust_test_module(text: str) -> str:
    idx = text.find("#[cfg(test)]")
    return text if idx < 0 else text[:idx]


def check_repo(repo_root: Path = ROOT_DIR) -> list[str]:
    errors: list[str] = []
    default_path = repo_root / "shared" / "network" / "default_endpoints.json"
    if not default_path.is_file():
        return [f"Missing {default_path}"]

    try:
        data = _load_json(default_path)
    except Exception as exc:
        return [f"Invalid JSON in {default_path}: {exc}"]

    for empty_str_key in (
        "cloud_url",
        "cloud_entitlement_pubkey",
        "coord_url",
        "relay_url",
        "relay_auth_token",
    ):
        val = str(data.get(empty_str_key, "")).strip()
        if val:
            errors.append(f"default_endpoints.json must keep '{empty_str_key}' empty (got {val!r})")

    for empty_list_key in ("pinned_ca_origins", "direct_domains"):
        val = data.get(empty_list_key, [])
        if not isinstance(val, list) or len(val) != 0:
            errors.append(f"default_endpoints.json must keep '{empty_list_key}' as []")

    releases = data.get("releases")
    if not isinstance(releases, dict):
        errors.append("default_endpoints.json must contain a 'releases' object")
    else:
        for rel_key in ("page_url", "list_api_url", "latest_api_url", "sparkle_feed_url"):
            raw = str(releases.get(rel_key, "")).strip()
            try:
                if not raw:
                    errors.append(f"default_endpoints.json releases.{rel_key} must be non-empty")
                else:
                    normalize_https_url(raw)
            except ValueError as exc:
                errors.append(f"Invalid releases.{rel_key}: {exc}")

        plist_path = repo_root / "products" / "tally-agent" / "macos" / "Resources" / "Info.plist"
        if plist_path.is_file():
            plist_data = plistlib.loads(plist_path.read_bytes())
            su_feed = str(plist_data.get("SUFeedURL", "")).strip()
            expected_feed = str(releases.get("sparkle_feed_url", "")).strip()
            if su_feed != expected_feed:
                errors.append(
                    f"Info.plist SUFeedURL ({su_feed!r}) != default_endpoints.json releases.sparkle_feed_url ({expected_feed!r})"
                )

    net_dir = repo_root / "shared" / "network"
    try:
        tracked = subprocess.check_output(
            ["git", "ls-files", "shared/network"],
            cwd=repo_root,
            text=True,
            stderr=subprocess.DEVNULL,
        ).splitlines()
        for rel in tracked:
            if rel.endswith(".crt") or rel.endswith(".pem"):
                errors.append(f"Certificate file must not be tracked in Git: {rel}")
    except (subprocess.SubprocessError, FileNotFoundError):
        if (net_dir / "tally-origin.crt").exists():
            errors.append("shared/network/tally-origin.crt must be removed from repo")

    for root_rel in SCAN_ROOTS:
        root_abs = repo_root / root_rel
        if not root_abs.exists():
            continue
        for dirpath, dirnames, filenames in os.walk(root_abs):
            dirnames[:] = [d for d in dirnames if d not in EXCLUDED_DIRS]
            for filename in filenames:
                fpath = Path(dirpath) / filename
                if fpath.suffix not in TEXT_EXTENSIONS or _is_test_file(fpath):
                    continue
                if fpath.name in ("default_endpoints.local.json", "local-origin.crt"):
                    continue
                try:
                    content = fpath.read_text(encoding="utf-8", errors="ignore")
                except OSError:
                    continue
                if fpath.suffix == ".rs":
                    content = _strip_rust_test_module(content)
                rel_path = fpath.relative_to(repo_root)
                for literal in FORBIDDEN_PROD_LITERALS:
                    if literal in content:
                        errors.append(f"Forbidden hardcoded literal {literal!r} found in {rel_path}")

    return errors


def emit_meeting_bundle(
    out_dir: Path,
    repo_root: Path = ROOT_DIR,
    environ: dict[str, str] | None = None,
) -> Path:
    cfg, ca_path = resolve_endpoints(repo_root=repo_root, environ=environ)
    out_dir.mkdir(parents=True, exist_ok=True)
    # Strip Agent-only coord_url, relay_url, and relay_auth_token from Tally Meeting bundles.
    meeting_pinned = [origin for origin in cfg["pinned_ca_origins"] if origin == cfg["cloud_url"]] if cfg["cloud_url"] else []
    meeting_payload = {
        "cloud_url": cfg["cloud_url"],
        "cloud_entitlement_pubkey": cfg["cloud_entitlement_pubkey"],
        "pinned_ca_origins": meeting_pinned,
        "releases": cfg["releases"],
    }
    json_path = out_dir / "cloud_endpoints.json"
    json_path.write_text(json.dumps(meeting_payload, indent=2) + "\n", encoding="utf-8")

    ca_dst = out_dir / "custom-ca.pem"
    if ca_path is not None:
        pem_text = ca_path.read_text(encoding="utf-8")
        if "-----BEGIN CERTIFICATE-----" not in pem_text:
            raise ValueError(f"Custom CA file does not contain a PEM certificate: {ca_path}")
        ca_dst.write_text(pem_text, encoding="utf-8")
    elif ca_dst.exists():
        ca_dst.unlink()
    return json_path


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="Verify open-source endpoint defaults and repo hygiene")
    parser.add_argument("--emit-meeting-bundle", type=Path, metavar="OUT_DIR", help="Emit minimal cloud_endpoints.json and optional custom-ca.pem for Tally Meeting")
    parser.add_argument("--print-resolved", action="store_true", help="Print resolved endpoints JSON (redacting relay token)")
    args = parser.parse_args(argv)

    if not (args.check or args.emit_meeting_bundle or args.print_resolved):
        args.check = True

    if args.check:
        errors = check_repo(ROOT_DIR)
        if errors:
            for err in errors:
                print(f"ERROR: {err}", file=sys.stderr)
            return 1
        print("OK: endpoint defaults and repo hygiene passed.")

    if args.emit_meeting_bundle is not None:
        out_json = emit_meeting_bundle(args.emit_meeting_bundle, ROOT_DIR)
        print(f"OK: wrote {out_json}")

    if args.print_resolved:
        cfg, ca_path = resolve_endpoints(ROOT_DIR)
        cfg["relay_auth_token"] = "<redacted>" if cfg["relay_auth_token"] else ""
        cfg["custom_ca_pem_present"] = ca_path is not None
        print(json.dumps(cfg, indent=2))

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
