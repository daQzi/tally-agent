#!/usr/bin/env bash
set -euo pipefail

SELF_TEST=0
FORCE_REGEN=0
EXPORT_DIR=""
CERT_NAME="Tally Local Dev"

while [[ $# -gt 0 ]]; do
  arg="$1"
  case "$arg" in
    --self-test)
      SELF_TEST=1
      ;;
    --force)
      FORCE_REGEN=1
      ;;
    --export-dir)
      shift
      if [[ $# -eq 0 ]]; then
        echo "ERROR: --export-dir requires a directory path" >&2
        exit 1
      fi
      EXPORT_DIR="$1"
      ;;
    --export-dir=*)
      EXPORT_DIR="${arg#*=}"
      ;;
    --help|-h)
      cat <<'EOF'
Usage: setup_local_codesign.sh [certificate-name] [--self-test] [--force] [--export-dir <dir>]

Creates and trusts a local self-signed Code Signing certificate in the login
keychain so repeated local Tally.app builds keep the same Designated
Requirement and reuse macOS TCC permissions (Screen Recording, Accessibility,
Audio/Microphone).

Options:
  certificate-name   Certificate Common Name (default: "Tally Local Dev")
  --self-test        Generate and validate cert/PKCS#12 in a temp directory
                     without modifying any Keychain.
  --force            Regenerate and import even if the certificate already exists.
  --export-dir <dir> Save tally-codesign.p12, tally-codesign.cer, and
                     p12-password.txt (chmod 600) outside the git repo for CI reuse.
EOF
      exit 0
      ;;
    -*)
      echo "Unknown option: $arg" >&2
      exit 1
      ;;
    *)
      CERT_NAME="$arg"
      ;;
  esac
  shift
done

# Use Apple's system LibreSSL rather than Homebrew OpenSSL 3+/4+, whose default
# PKCS#12 ciphers are rejected by `security import` on macOS.
OPENSSL_BIN="/usr/bin/openssl"
if [[ ! -x "$OPENSSL_BIN" ]]; then
  OPENSSL_BIN="$(command -v openssl)"
fi

if [[ "$SELF_TEST" -eq 0 && "$FORCE_REGEN" -eq 0 ]]; then
  if security find-identity -v -p codesigning 2>/dev/null | grep -Fq "\"$CERT_NAME\""; then
    echo "[setup_local_codesign] Trusted code signing identity '$CERT_NAME' already exists."
    if [[ -n "$EXPORT_DIR" ]]; then
      echo "[setup_local_codesign] Note: existing private key lives inside macOS Keychain; pass --force --export-dir '$EXPORT_DIR' only if you want a newly generated exportable pair, or export '$CERT_NAME' from Keychain Access.app."
    fi
    echo "[setup_local_codesign] You can run ./products/tally-agent/macos/Scripts/bundle_app.sh directly."
    exit 0
  fi
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

CONF_PATH="$TMP_DIR/codesign.cnf"
KEY_PATH="$TMP_DIR/codesign.key"
CERT_PEM="$TMP_DIR/codesign.crt"
P12_PATH="$TMP_DIR/codesign.p12"

cat >"$CONF_PATH" <<EOF
[req]
distinguished_name = req_dn
x509_extensions = codesign_ext
prompt = no

[req_dn]
CN = $CERT_NAME

[codesign_ext]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
subjectKeyIdentifier = hash
EOF

"$OPENSSL_BIN" req -x509 -newkey rsa:2048 -nodes -sha256 -days 3650 \
  -keyout "$KEY_PATH" \
  -out "$CERT_PEM" \
  -config "$CONF_PATH" \
  -extensions codesign_ext >/dev/null 2>&1

P12_PASS="$("$OPENSSL_BIN" rand -hex 16)"

"$OPENSSL_BIN" pkcs12 -export \
  -out "$P12_PATH" \
  -inkey "$KEY_PATH" \
  -in "$CERT_PEM" \
  -name "$CERT_NAME" \
  -passout "pass:$P12_PASS"

if [[ "$SELF_TEST" -eq 1 ]]; then
  CERT_TEXT="$("$OPENSSL_BIN" x509 -in "$CERT_PEM" -noout -text)"
  echo "$CERT_TEXT" | grep -Fq "CN=$CERT_NAME" || echo "$CERT_TEXT" | grep -Fq "CN = $CERT_NAME"
  echo "$CERT_TEXT" | grep -Fq "Code Signing"
  "$OPENSSL_BIN" pkcs12 -in "$P12_PATH" -nokeys -passin "pass:$P12_PASS" >/dev/null
  echo "[setup_local_codesign] SELF-TEST PASS: generated and verified Code Signing cert + PKCS#12 for '$CERT_NAME' via $OPENSSL_BIN."
  exit 0
fi

if [[ -n "$EXPORT_DIR" ]]; then
  mkdir -p "$EXPORT_DIR"
  chmod 700 "$EXPORT_DIR"
  cp "$P12_PATH" "$EXPORT_DIR/tally-codesign.p12"
  "$OPENSSL_BIN" x509 -in "$CERT_PEM" -outform DER -out "$EXPORT_DIR/tally-codesign.cer"
  printf '%s\n' "$P12_PASS" > "$EXPORT_DIR/p12-password.txt"
  chmod 600 "$EXPORT_DIR/tally-codesign.p12" "$EXPORT_DIR/tally-codesign.cer" "$EXPORT_DIR/p12-password.txt"
  echo "[setup_local_codesign] Exported CI codesign bundle to $EXPORT_DIR (NEVER commit private keys or passwords!)."
fi

LOGIN_KEYCHAIN="$(security login-keychain 2>/dev/null | head -n 1 | sed 's/^[[:space:]]*"//; s/"[[:space:]]*$//')"
if [[ -z "$LOGIN_KEYCHAIN" ]]; then
  LOGIN_KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"
fi

echo "[setup_local_codesign] Importing '$CERT_NAME' into $LOGIN_KEYCHAIN..."
security import "$P12_PATH" -k "$LOGIN_KEYCHAIN" -P "$P12_PASS" -T /usr/bin/codesign -T /usr/bin/security

echo "[setup_local_codesign] Trusting '$CERT_NAME' for Code Signing (approve the macOS Keychain prompt if asked)..."
security add-trusted-cert -p codeSign -k "$LOGIN_KEYCHAIN" "$CERT_PEM"

if security find-identity -v -p codesigning 2>/dev/null | grep -Fq "\"$CERT_NAME\""; then
  echo "[setup_local_codesign] SUCCESS: '$CERT_NAME' is ready!"
  echo "[setup_local_codesign] Now run: ./products/tally-agent/macos/Scripts/bundle_app.sh"
else
  echo "[setup_local_codesign] ERROR: Imported '$CERT_NAME' but it is not yet listed as a valid code signing identity." >&2
  security find-identity -p codesigning >&2 || true
  exit 1
fi
