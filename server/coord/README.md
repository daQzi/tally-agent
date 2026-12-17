# Tally Self-Hosted Coordination & Relay Server

This directory provides the lightweight FastAPI coordination service (`app.py`) and end-to-end encrypted push relay (`push.py`) for self-hosting Tally cross-network remote connections.

## Features

- **Device Code Lookup (`/v1/register`, `/v1/resolve/{code}`, `/v1/resolve-endpoint/{id}`)**: Ed25519 signature verification and zero-knowledge salted PIN proof with per-IP and per-code rate limiting.
- **Bootstrap Discovery (`/v1/bootstrap`)**: Advertises your configured coordinator and relay pool URLs.
- **Blind Push Relay (`/v1/push/*`)**: Forwards client-encrypted notification payloads without inspecting content.

## Configuration (Environment Variables)

| Variable | Description | Example |
| --- | --- | --- |
| `COORD_PUBLIC_URL` | Public HTTPS URL of this coordinator | `https://coord.example.com` |
| `RELAY_PUBLIC_URLS` | Comma-separated public HTTPS URLs of your relay nodes | `https://relay.example.com` |
| `COORD_CORS_ORIGINS` | Comma-separated allowed CORS origins | `https://example.com` |
| `COORD_DIRECT_DOMAINS` | Optional comma-separated direct domains | `` |
| `COORD_DB_PATH` | SQLite path for device registrations | `/data/coord.sqlite` |
| `PUSH_DB_PATH` | SQLite path for encrypted push tokens | `/data/push.sqlite` |

## Quick Start

1. Build and start from repository root:
   ```bash
   docker build -f server/coord/Dockerfile -t tally-coord .
   docker run -d --name tally-coord --restart unless-stopped \
     -e COORD_PUBLIC_URL=https://coord.example.com \
     -e RELAY_PUBLIC_URLS=https://relay.example.com \
     -e COORD_CORS_ORIGINS=https://example.com \
     -p 127.0.0.1:8080:8080 \
     -v tally-coord-data:/data \
     tally-coord
   ```
   Or adapt [`docker-compose.example.yml`](docker-compose.example.yml) behind Caddy / Nginx with HTTPS termination.

2. In Tally desktop & mobile click the current version ten times in **About / Updates** to open **Operations & Diagnostics**; then, enter your `https://coord.example.com` and `https://relay.example.com` URLs (or inject them at build time via `TALLY_COORD_URL` / `TALLY_RELAY_URL`). Save and restart both clients.

## Unit Tests

```bash
pip install -r server/coord/requirements.txt
python3 -m unittest -v server/coord/test_coord.py server/coord/test_push.py
```
