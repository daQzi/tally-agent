# Security Policy

## Supported Versions

| Version | Supported |
|---|---|
| `2.0.x` | Yes |

## Reporting a Vulnerability

If you discover a security vulnerability in Tally, please do **not** open a public issue with exploit details. Instead:

1. Use **GitHub Security Advisories** ("Report a vulnerability") on the repository, or contact the maintainers privately with reproduction details and affected platforms.
2. Include steps to reproduce, affected components (`packages/*`, `products/*`, `server/coord`, or `third_party`), and impact.

## Build-Time Secret & Endpoint Injection

The open-source repository ships **no production server addresses, domains, or CA certificates** in `shared/network/default_endpoints.json`. Open-source builds run completely self-hostable out of the box (LAN, direct IP, Tailscale, or user-configured coordinator/relay via **Self-Hosted Network Service** in Settings with `/v1/bootstrap` auto-discovery).

Official commercial packages inject endpoints strictly at compile time (`TALLY_CLOUD_URL`, optional `TALLY_PINNED_CA_ORIGINS`, and optional `TALLY_CUSTOM_CA_PEM` for IP-TLS origins). After sign-in, Cloud dynamically supplies `coord_url` + `direct_domains` via `/v1/products/tally/entitlements` and short-lived `relay_url + ticket` strictly via `/v1/products/tally/relay/lease`. No CA private key, API key, relay token, entitlement private key, or signing keystore is committed or bundled. Local developers may use gitignored `shared/network/default_endpoints.local.json` (bypassed when `TALLY_IGNORE_LOCAL_ENDPOINTS=1`).

| Variable | Scope | Purpose |
|---|---|---|
| `TALLY_IGNORE_LOCAL_ENDPOINTS` | Build / CI (`=1`) | Ignore local `shared/network/default_endpoints.local.json` |
| `TALLY_CLOUD_URL` | Transport Core / Shared Clients | Official Tally Cloud account & entitlement API origin |
| `TALLY_CLOUD_ENTITLEMENT_PUBKEY` | Transport Core / Shared Clients | Optional Ed25519 public key for signed entitlement payloads |
| `TALLY_PINNED_CA_ORIGINS` | Transport Core / Shared Clients | Comma-separated bare HTTPS origins allowed to trust `TALLY_CUSTOM_CA_PEM` |
| `TALLY_CUSTOM_CA_PEM` | Transport Core / Shared Clients | Path to optional custom root CA PEM strictly scoped to `TALLY_PINNED_CA_ORIGINS` |
| `TALLY_DIRECT_DOMAINS` | Transport Core | Optional direct-routing domain suffixes for proxy rules |
| `TALLY_COORD_URL` | Transport Core | Optional compile-time coordination server origin |
| `TALLY_RELAY_URL` | Transport Core | Optional compile-time relay server origin(s) |
| `TALLY_RELAY_AUTH_TOKEN` | Transport Core | Optional bearer token for custom relay |
| `TALLY_RELEASES_PAGE` / `TALLY_RELEASES_LIST_API` / `TALLY_LATEST_RELEASE_API` | Transport / Desktop | Override GitHub Releases update endpoints |
| `TALLY_SPARKLE_PUBLIC_KEY` / `TALLY_SU_FEED_URL` | `products/tally-agent/macos/Scripts/bundle_app.sh` | Sparkle EdDSA public key & appcast feed URL |
| `TALLY_KEYSTORE_FILE` / `TALLY_KEYSTORE_PASSWORD` / `TALLY_KEY_ALIAS` / `TALLY_KEY_PASSWORD` | `products/tally-agent/android` | Android release APK signing configuration |
| `COORD_CORS_ORIGINS` / `COORD_PUBLIC_URL` / `RELAY_PUBLIC_URLS` / `COORD_DIRECT_DOMAINS` | `server/coord` | Self-hosted coordinator runtime configuration |
