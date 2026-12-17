# Security Policy

## Supported Versions

| Version | Supported |
|---|---|
| `1.0.x` | Yes |

## Reporting a Vulnerability

If you discover a security vulnerability in Tally, please do **not** open a public issue with exploit details. Instead:

1. Use **GitHub Security Advisories** ("Report a vulnerability") on the repository once hosted, or contact the maintainers privately with reproduction details and affected platforms.
2. Include steps to reproduce, affected components (`apps/*`, `server/coord`, or `third_party/openuu`), and impact.

## Build-Time Secret & Endpoint Injection

The open-source repository contains **zero** embedded production endpoints, relay bearer tokens, private CA certificates, or signing keystores. All deployment-specific configuration is injected via build/runtime environment variables (or ignored local overrides such as `.env` and `shared/network/default_endpoints.local.json`):

| Variable | Scope | Purpose |
|---|---|---|
| `TALLY_COORD_URL` | Rust `openuu-core` | Default coordination server URL |
| `TALLY_RELAY_URL` | Rust `openuu-core` | Default relay server URL(s) |
| `TALLY_RELAY_AUTH_TOKEN` | Rust `openuu-core` | Bearer token for custom relay |
| `TALLY_CUSTOM_CA_PEM` | Rust `openuu-core` | Path to optional custom root CA PEM for private relay/coord endpoints |
| `TALLY_RELEASES_PAGE` / `TALLY_RELEASES_LIST_API` / `TALLY_LATEST_RELEASE_API` | Rust / Desktop | Override GitHub Releases update endpoints |
| `TALLY_WEB_GATEWAY` / `TALLY_WEB_CLIENT_URL` | `openuu-web` / Desktop | Web client gateway / share link base URL |
| `TALLY_SPARKLE_PUBLIC_KEY` / `TALLY_SU_FEED_URL` | `apps/macos/Scripts/bundle_app.sh` | Sparkle EdDSA public key & appcast feed URL |
| `TALLY_KEYSTORE_FILE` / `TALLY_KEYSTORE_PASSWORD` / `TALLY_KEY_ALIAS` / `TALLY_KEY_PASSWORD` | `apps/android` | Android release APK signing configuration |
| `COORD_CORS_ORIGINS` / `COORD_PUBLIC_URL` / `RELAY_PUBLIC_URLS` / `COORD_DIRECT_DOMAINS` | `server/coord` | Self-hosted coordinator runtime configuration |
