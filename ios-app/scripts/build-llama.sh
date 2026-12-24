#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IOS_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
REPO_DIR="$(cd "$IOS_DIR/.." && pwd)"
LLAMA_DIR="${MOBILECORE_LLAMA_CPP_DIR:-$REPO_DIR/android-app/third_party/llama.cpp}"

if [[ ! -f "$LLAMA_DIR/CMakeLists.txt" ]]; then
  cat >&2 <<MSG
llama.cpp checkout was not found at:
  $LLAMA_DIR

Restore it first:
  cd "$REPO_DIR/android-app"
  ./scripts/bootstrap-llama.sh

Or set MOBILECORE_LLAMA_CPP_DIR to an existing llama.cpp checkout.
MSG
  exit 1
fi

find_tool() {
  local tool_name="$1"
  if command -v "$tool_name" >/dev/null 2>&1; then
    command -v "$tool_name"
    return 0
  fi

  local android_sdk="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}}"
  local candidate
  candidate="$(find "$android_sdk/cmake" -maxdepth 3 -type f -name "$tool_name" 2>/dev/null | sort | tail -n 1 || true)"
  if [[ -n "$candidate" && -x "$candidate" ]]; then
    printf '%s\n' "$candidate"
    return 0
  fi

  return 1
}

CMAKE_BIN="${CMAKE_BIN:-$(find_tool cmake || true)}"
NINJA_BIN="${NINJA_BIN:-$(find_tool ninja || true)}"

if [[ -z "$CMAKE_BIN" ]]; then
  echo "CMake was not found. Install CMake or Android SDK CMake 3.22.1+." >&2
  exit 1
fi

PLATFORM="${PLATFORM_NAME:-iphonesimulator}"
CONFIG="${CONFIGURATION:-Debug}"
HOST_ARCH="$(uname -m)"

if [[ -z "${SDKROOT:-}" ]]; then
  if [[ "$PLATFORM" == "iphoneos" ]]; then
    SDKROOT="$(xcrun --sdk iphoneos --show-sdk-path)"
  else
    SDKROOT="$(xcrun --sdk iphonesimulator --show-sdk-path)"
  fi
fi

ARCH_LIST="${ARCHS:-}"
if [[ -z "$ARCH_LIST" ]]; then
  if [[ "$PLATFORM" == "iphoneos" ]]; then
    ARCH_LIST="arm64"
  elif [[ "$HOST_ARCH" == "arm64" ]]; then
    ARCH_LIST="arm64"
  else
    ARCH_LIST="x86_64"
  fi
fi

# Determine Metal & Accelerate flags.
# Metal + embedded shader library is enabled for iphoneos and arm64 iphonesimulator.
ENABLE_ACCELERATE="${MOBILECORE_ENABLE_ACCELERATE:-ON}"
ENABLE_METAL="${MOBILECORE_ENABLE_METAL:-AUTO}"
METAL_EMBED="OFF"

if [[ "$ENABLE_METAL" == "AUTO" ]]; then
  if [[ "$PLATFORM" == "iphoneos" ]]; then
    ENABLE_METAL="ON"
    METAL_EMBED="ON"
  elif [[ "$ARCH_LIST" == "arm64" ]]; then
    ENABLE_METAL="ON"
    METAL_EMBED="ON"
  else
    echo "[build-llama] Disabling Metal for non-arm64 simulator ARCHS='$ARCH_LIST'"
    ENABLE_METAL="OFF"
    METAL_EMBED="OFF"
  fi
elif [[ "$ENABLE_METAL" == "ON" ]]; then
  if [[ "$ARCH_LIST" == *"x86_64"* && "$PLATFORM" == "iphonesimulator" ]]; then
    echo "[build-llama] Warning: x86_64 simulator requested; disabling Metal embedded library"
    ENABLE_METAL="OFF"
    METAL_EMBED="OFF"
  else
    METAL_EMBED="ON"
  fi
fi

ARCHS_CMAKE="$(printf '%s' "$ARCH_LIST" | tr ' ' ';')"
BUILD_DIR="$IOS_DIR/build/llama-$PLATFORM-$CONFIG"
JOBS="${LLAMA_BUILD_JOBS:-4}"

generator_args=()
if [[ -n "$NINJA_BIN" ]]; then
  generator_args=(-G Ninja -DCMAKE_MAKE_PROGRAM="$NINJA_BIN")
fi

# Clean CMake cache if backend/arch selection changed to avoid stale artifacts.
STAMP_FILE="$BUILD_DIR/.mobilecore-build-stamp"
WANT_STAMP="platform=$PLATFORM|config=$CONFIG|archs=$ARCHS_CMAKE|metal=$ENABLE_METAL|embed=$METAL_EMBED|accel=$ENABLE_ACCELERATE|llama=$(git -C "$LLAMA_DIR" rev-parse HEAD 2>/dev/null || echo unknown)"
if [[ -f "$STAMP_FILE" && "$(cat "$STAMP_FILE")" != "$WANT_STAMP" ]]; then
  echo "[build-llama] Configuration changed, resetting build dir: $BUILD_DIR"
  rm -rf "$BUILD_DIR"
fi
mkdir -p "$BUILD_DIR"

echo "[build-llama] Configuring llama.cpp for $PLATFORM ($CONFIG, arch=$ARCHS_CMAKE, Metal=$ENABLE_METAL, Embed=$METAL_EMBED, Accelerate=$ENABLE_ACCELERATE, jobs=$JOBS)"

"$CMAKE_BIN" \
  -S "$LLAMA_DIR" \
  -B "$BUILD_DIR" \
  "${generator_args[@]}" \
  -DCMAKE_SYSTEM_NAME=iOS \
  -DCMAKE_OSX_SYSROOT="$SDKROOT" \
  -DCMAKE_OSX_ARCHITECTURES="$ARCHS_CMAKE" \
  -DCMAKE_OSX_DEPLOYMENT_TARGET="${IPHONEOS_DEPLOYMENT_TARGET:-17.0}" \
  -DCMAKE_BUILD_TYPE="$CONFIG" \
  -DBUILD_SHARED_LIBS=OFF \
  -DLLAMA_BUILD_COMMON=OFF \
  -DLLAMA_BUILD_TESTS=OFF \
  -DLLAMA_BUILD_TOOLS=OFF \
  -DLLAMA_BUILD_EXAMPLES=OFF \
  -DLLAMA_BUILD_SERVER=OFF \
  -DLLAMA_BUILD_APP=OFF \
  -DLLAMA_BUILD_UI=OFF \
  -DLLAMA_ALL_WARNINGS=OFF \
  -DLLAMA_ALL_WARNINGS_3RD_PARTY=OFF \
  -DGGML_ALL_WARNINGS=OFF \
  -DGGML_ALL_WARNINGS_3RD_PARTY=OFF \
  -DGGML_NATIVE=OFF \
  -DGGML_OPENMP=OFF \
  -DGGML_BLAS="$ENABLE_ACCELERATE" \
  -DGGML_ACCELERATE="$ENABLE_ACCELERATE" \
  -DGGML_METAL="$ENABLE_METAL" \
  -DGGML_METAL_EMBED_LIBRARY="$METAL_EMBED" \
  -DGGML_METAL_SHADER_DEBUG=OFF \
  -DGGML_VULKAN=OFF \
  -DGGML_CPU_KLEIDIAI=OFF

"$CMAKE_BIN" --build "$BUILD_DIR" --target llama --parallel "$JOBS"

# Collect built static libs into a predictable flat directory for Xcode linking.
LIB_OUT="$BUILD_DIR/mobilecore-libs"
rm -rf "$LIB_OUT"
mkdir -p "$LIB_OUT"

for lib in libllama.a libggml.a libggml-cpu.a libggml-base.a libggml-metal.a libggml-blas.a; do
  found="$(find "$BUILD_DIR" -path "$LIB_OUT" -prune -o -name "$lib" -print | head -n 1 || true)"
  if [[ -n "$found" ]]; then
    cp -f "$found" "$LIB_OUT/$lib"
  fi
done

# Create empty archive placeholders for optional backend libs when disabled
# so Xcode's OTHER_LDFLAGS stay deterministic across arm64/x86_64 builds.
for opt_lib in libggml-metal.a libggml-blas.a; do
  if [[ ! -f "$LIB_OUT/$opt_lib" ]]; then
    echo "[build-llama] Creating empty placeholder for optional $opt_lib"
    ar rcs "$LIB_OUT/$opt_lib"
  fi
done

printf '%s\n' "$WANT_STAMP" > "$STAMP_FILE"
echo "[build-llama] Done. Libraries in $LIB_OUT:"
ls -lh "$LIB_OUT"
