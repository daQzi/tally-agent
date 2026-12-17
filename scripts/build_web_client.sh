#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export PATH="/opt/homebrew/opt/rustup/bin:$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"

OUT_DIR="$ROOT_DIR/apps/web/pkg"
mkdir -p "$OUT_DIR"

echo "==> 1/3 Compiling openuu-web -> wasm32-unknown-unknown (release)..."
RUSTFLAGS='--cfg getrandom_backend="wasm_js"' \
  cargo build \
    --manifest-path "$ROOT_DIR/third_party/openuu/crates/openuu-web/Cargo.toml" \
    --target wasm32-unknown-unknown \
    --release

WASM_IN="$ROOT_DIR/third_party/openuu/crates/openuu-web/target/wasm32-unknown-unknown/release/openuu_web.wasm"
if [ ! -f "$WASM_IN" ]; then
  echo "ERROR: Expected WASM artifact not found at $WASM_IN" >&2
  exit 1
fi

echo "==> 2/3 Running wasm-bindgen -> $OUT_DIR ..."
rm -rf "$OUT_DIR"/*
wasm-bindgen \
  --target web \
  --no-typescript \
  --out-dir "$OUT_DIR" \
  "$WASM_IN"

if command -v wasm-opt >/dev/null 2>&1; then
  echo "==> 3/3 Optimizing WASM binary with wasm-opt (-Oz)..."
  wasm-opt -Oz --strip-debug --enable-bulk-memory --enable-nontrapping-float-to-int --enable-sign-ext \
    "$OUT_DIR/openuu_web_bg.wasm" -o "$OUT_DIR/openuu_web_bg.wasm"
else
  echo "==> 3/3 wasm-opt not found, skipping extra size pass."
fi

ls -lh "$OUT_DIR"
echo "==> Tally Web WASM bundle ready in $OUT_DIR"
