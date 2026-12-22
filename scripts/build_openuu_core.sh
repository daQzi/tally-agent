#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export PATH="$HOME/.rustup/toolchains/stable-aarch64-apple-darwin/bin:$HOME/.cargo/bin:$PATH"
export ANDROID_HOME="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
export ANDROID_SDK_ROOT="$ANDROID_HOME"

MANIFEST="$ROOT_DIR/third_party/openuu/Cargo.toml"
INCLUDE_DIR="$ROOT_DIR/third_party/openuu/crates/openuu-core/include"
NDK_VERSION="${ANDROID_NDK_VERSION:-28.2.13676358}"
NDK_DIR="$ANDROID_HOME/ndk/$NDK_VERSION"

BUILD_MACOS=false
BUILD_MACOS_UNIVERSAL=false
BUILD_ANDROID=false
BUILD_IOS_DEVICE=false
BUILD_IOS_SIM=false
BUILD_WINDOWS=false

for arg in "$@"; do
  case "$arg" in
    --macos)
      BUILD_MACOS=true
      ;;
    --macos-universal)
      BUILD_MACOS_UNIVERSAL=true
      ;;
    --android)
      BUILD_ANDROID=true
      ;;
    --ios)
      BUILD_IOS_DEVICE=true
      BUILD_IOS_SIM=true
      ;;
    --ios-device)
      BUILD_IOS_DEVICE=true
      ;;
    --ios-sim)
      BUILD_IOS_SIM=true
      ;;
    --windows)
      BUILD_WINDOWS=true
      ;;
    --all)
      BUILD_MACOS=true
      BUILD_ANDROID=true
      BUILD_IOS_DEVICE=true
      BUILD_IOS_SIM=true
      BUILD_WINDOWS=true
      ;;
    *)
      echo "Unknown option: $arg (supported: --macos, --macos-universal, --android, --ios, --ios-device, --ios-sim, --windows, --all)" >&2
      exit 1
      ;;
  esac
done

if [ "$BUILD_MACOS" = false ] && [ "$BUILD_MACOS_UNIVERSAL" = false ] && [ "$BUILD_ANDROID" = false ] && [ "$BUILD_IOS_DEVICE" = false ] && [ "$BUILD_IOS_SIM" = false ] && [ "$BUILD_WINDOWS" = false ]; then
  BUILD_MACOS=true
  BUILD_ANDROID=true
fi

if [ "$BUILD_MACOS_UNIVERSAL" = true ]; then
  echo "==> Building transport core (macOS Universal arm64 + x86_64 release staticlib)..."
  export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-15.0}"
  cargo build --manifest-path "$MANIFEST" -p openuu-core --release --no-default-features --target aarch64-apple-darwin
  cargo build --manifest-path "$MANIFEST" -p openuu-core --release --no-default-features --target x86_64-apple-darwin

  ARM_LIB="$ROOT_DIR/third_party/openuu/target/aarch64-apple-darwin/release/libopenuu_core.a"
  X64_LIB="$ROOT_DIR/third_party/openuu/target/x86_64-apple-darwin/release/libopenuu_core.a"
  if [ ! -f "$ARM_LIB" ] || [ ! -f "$X64_LIB" ]; then
    echo "ERROR: Expected arm64/x86_64 staticlibs not found ($ARM_LIB, $X64_LIB)" >&2
    exit 1
  fi

  MAC_OUT_DIR="$ROOT_DIR/third_party/openuu/target/release"
  MAC_LIB="$MAC_OUT_DIR/libopenuu_core.a"
  mkdir -p "$MAC_OUT_DIR"
  rm -f "$MAC_OUT_DIR/libopenuu_core.dylib" "$MAC_OUT_DIR/deps/libopenuu_core"*.dylib
  lipo -create "$ARM_LIB" "$X64_LIB" -output "$MAC_LIB"
  ls -lh "$MAC_LIB"
  lipo -info "$MAC_LIB"
  ARCHS="$(lipo -archs "$MAC_LIB")"
  if [[ "$ARCHS" != *"arm64"* || "$ARCHS" != *"x86_64"* ]]; then
    echo "ERROR: Universal staticlib missing required archs (got: $ARCHS)" >&2
    exit 1
  fi
elif [ "$BUILD_MACOS" = true ]; then
  echo "==> Building transport core (macOS release staticlib)..."
  export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-15.0}"
  cargo build --manifest-path "$MANIFEST" -p openuu-core --release --no-default-features
  MAC_LIB="$ROOT_DIR/third_party/openuu/target/release/libopenuu_core.a"
  rm -f "$ROOT_DIR/third_party/openuu/target/release/libopenuu_core.dylib" "$ROOT_DIR/third_party/openuu/target/release/deps/libopenuu_core"*.dylib
  if [ ! -f "$MAC_LIB" ]; then
    echo "ERROR: Expected macOS staticlib not found: $MAC_LIB" >&2
    exit 1
  fi
  ls -lh "$MAC_LIB"
  lipo -info "$MAC_LIB" || true
fi

if [ "$BUILD_ANDROID" = true ]; then
  if [ -d "$NDK_DIR/toolchains/llvm/prebuilt/darwin-arm64/bin" ]; then
    TOOLCHAIN_BIN="$NDK_DIR/toolchains/llvm/prebuilt/darwin-arm64/bin"
  elif [ -d "$NDK_DIR/toolchains/llvm/prebuilt/darwin-x86_64/bin" ]; then
    TOOLCHAIN_BIN="$NDK_DIR/toolchains/llvm/prebuilt/darwin-x86_64/bin"
  elif [ -d "$NDK_DIR/toolchains/llvm/prebuilt/linux-x86_64/bin" ]; then
    TOOLCHAIN_BIN="$NDK_DIR/toolchains/llvm/prebuilt/linux-x86_64/bin"
  else
    echo "ERROR: Android NDK LLVM prebuilt toolchain not found under $NDK_DIR/toolchains/llvm/prebuilt" >&2
    exit 1
  fi

  export CC_aarch64_linux_android="$TOOLCHAIN_BIN/aarch64-linux-android26-clang"
  export CXX_aarch64_linux_android="$TOOLCHAIN_BIN/aarch64-linux-android26-clang++"
  export AR_aarch64_linux_android="$TOOLCHAIN_BIN/llvm-ar"
  export RANLIB_aarch64_linux_android="$TOOLCHAIN_BIN/llvm-ranlib"
  export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$TOOLCHAIN_BIN/aarch64-linux-android26-clang"
  export CARGO_TARGET_AARCH64_LINUX_ANDROID_AR="$TOOLCHAIN_BIN/llvm-ar"
  export PATH="$TOOLCHAIN_BIN:$PATH"

  echo "==> Building transport core (Android aarch64-linux-android release staticlib)..."
  cargo build --manifest-path "$MANIFEST" -p openuu-core --release --no-default-features --target aarch64-linux-android

  SRC_LIB="$ROOT_DIR/third_party/openuu/target/aarch64-linux-android/release/libopenuu_core.a"
  if [ ! -f "$SRC_LIB" ]; then
    echo "ERROR: Expected Android staticlib not found: $SRC_LIB" >&2
    exit 1
  fi

  JNI_DST="$ROOT_DIR/products/tally-agent/android/app/src/main/jniLibs-static/arm64-v8a"
  mkdir -p "$JNI_DST"
  cp "$SRC_LIB" "$JNI_DST/libopenuu_core.a"
  ls -lh "$JNI_DST/libopenuu_core.a"
  file "$JNI_DST/libopenuu_core.a" || true
fi

if [ "$BUILD_IOS_DEVICE" = true ] || [ "$BUILD_IOS_SIM" = true ]; then
  if [ "$BUILD_IOS_DEVICE" = true ] && ! xcrun --sdk iphoneos --show-sdk-path >/dev/null 2>&1; then
    echo "ERROR: Full Xcode (iOS SDK) is required to build DingPinTransport.xcframework for iOS." >&2
    exit 1
  fi
  echo "==> Building transport core for iOS -> DingPinTransport.xcframework..."
  XC_DIR="$ROOT_DIR/products/tally-agent/ios/Frameworks"
  XC_OUT="$XC_DIR/DingPinTransport.xcframework"
  mkdir -p "$XC_DIR"
  rm -rf "$XC_OUT"

  XC_ARGS=()
  export IPHONEOS_DEPLOYMENT_TARGET="${IPHONEOS_DEPLOYMENT_TARGET:-17.0}"
  if [ "$BUILD_IOS_DEVICE" = true ]; then
    cargo build --manifest-path "$MANIFEST" -p openuu-core --release --no-default-features --target aarch64-apple-ios
    IOS_DEV_LIB="$ROOT_DIR/third_party/openuu/target/aarch64-apple-ios/release/libopenuu_core.a"
    XC_ARGS+=(-library "$IOS_DEV_LIB" -headers "$INCLUDE_DIR")
  fi

  if [ "$BUILD_IOS_SIM" = true ] && xcrun --sdk iphonesimulator --show-sdk-path >/dev/null 2>&1; then
    cargo build --manifest-path "$MANIFEST" -p openuu-core --release --no-default-features --target aarch64-apple-ios-sim
    IOS_SIM_LIB="$ROOT_DIR/third_party/openuu/target/aarch64-apple-ios-sim/release/libopenuu_core.a"
    XC_ARGS+=(-library "$IOS_SIM_LIB" -headers "$INCLUDE_DIR")
  fi

  xcodebuild -create-xcframework "${XC_ARGS[@]}" -output "$XC_OUT"
  ls -ld "$XC_OUT"
fi

if [ "$BUILD_WINDOWS" = true ]; then
  echo "==> Building transport core dynamic library -> dingpin_transport.dll..."
  WIN_OUT_DIR="$ROOT_DIR/products/tally-agent/windows/native/out"
  mkdir -p "$WIN_OUT_DIR"
  WIN_TARGET="${WINDOWS_RUST_TARGET:-}"
  if [ -n "$WIN_TARGET" ]; then
    cargo rustc --manifest-path "$MANIFEST" -p openuu-core --lib --release --no-default-features --target "$WIN_TARGET" --crate-type cdylib
    SRC_DLL="$ROOT_DIR/third_party/openuu/target/$WIN_TARGET/release/openuu_core.dll"
  else
    cargo rustc --manifest-path "$MANIFEST" -p openuu-core --lib --release --no-default-features --crate-type cdylib
    SRC_DLL="$ROOT_DIR/third_party/openuu/target/release/openuu_core.dll"
  fi
  if [ -f "$SRC_DLL" ]; then
    cp "$SRC_DLL" "$WIN_OUT_DIR/dingpin_transport.dll"
    ls -lh "$WIN_OUT_DIR/dingpin_transport.dll"
  else
    echo "WARNING: openuu_core.dll not found at $SRC_DLL (cross-compiling requires Windows target toolchain)." >&2
  fi
fi

echo "==> Done building DingPin transport core."
