# Security Policy

## Supported Versions

| Version | Supported |
|---|---|
| `1.0.x` | Yes |

## Reporting a Vulnerability

If you discover a security vulnerability in Tally, please do **not** open a public issue with exploit details. Instead:

1. Use **GitHub Security Advisories** ("Report a vulnerability") on the repository once hosted, or contact the maintainers privately with reproduction details and affected platforms.
2. Include steps to reproduce, affected components (`apps/*`, `server/coord`, or `third_party`), and impact.

## Build-Time Secret & Endpoint Injection

The public defaults are `https://61.184.23.186` for coordination and relay, and `https://api.code1024.cc/v1` for desktop AI. The public CA certificate in `shared/network/tally-origin.crt` is scoped to the Tally HTTPS origin. No CA private key, API key, relay token or signing keystore is bundled. Custom builds may use these overrides:

| Variable | Scope | Purpose |
|---|---|---|
| `TALLY_COORD_URL` | Transport Core | Default coordination server URL |
| `TALLY_RELAY_URL` | Transport Core | Default relay server URL(s) |
| `TALLY_RELAY_AUTH_TOKEN` | Transport Core | Bearer token for custom relay |
| `TALLY_CUSTOM_CA_PEM` | Transport Core | Path to optional custom root CA PEM for private relay/coord endpoints |
| `TALLY_RELEASES_PAGE` / `TALLY_RELEASES_LIST_API` / `TALLY_LATEST_RELEASE_API` | Transport / Desktop | Override GitHub Releases update endpoints |
| `TALLY_SPARKLE_PUBLIC_KEY` / `TALLY_SU_FEED_URL` | `apps/macos/Scripts/bundle_app.sh` | Sparkle EdDSA public key & appcast feed URL |
| `TALLY_KEYSTORE_FILE` / `TALLY_KEYSTORE_PASSWORD` / `TALLY_KEY_ALIAS` / `TALLY_KEY_PASSWORD` | `apps/android` | Android release APK signing configuration |
| `COORD_CORS_ORIGINS` / `COORD_PUBLIC_URL` / `RELAY_PUBLIC_URLS` / `COORD_DIRECT_DOMAINS` | `server/coord` | Self-hosted coordinator runtime configuration |
