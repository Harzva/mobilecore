#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
LLAMA_DIR="${MOBILECORE_LLAMA_CPP_DIR:-$APP_DIR/third_party/llama.cpp}"
LLAMA_REPO="${MOBILECORE_LLAMA_CPP_REPO:-https://github.com/ggml-org/llama.cpp.git}"
LLAMA_REF="${MOBILECORE_LLAMA_CPP_REF:-2ed8d0971bdc7b488dd58d21fd6ce1a0dc2b5737}"
TARBALL_URL="https://codeload.github.com/ggml-org/llama.cpp/tar.gz/${LLAMA_REF}"

if [[ -f "$LLAMA_DIR/CMakeLists.txt" && -f "$LLAMA_DIR/.mobilecore-llama-ref" ]]; then
  EXISTING_REF="$(cat "$LLAMA_DIR/.mobilecore-llama-ref" | tr -d '[:space:]')"
  if [[ "$EXISTING_REF" == "$LLAMA_REF" ]]; then
    echo "llama.cpp is already ready at $LLAMA_DIR ($EXISTING_REF)"
    exit 0
  fi
fi

if [[ -d "$LLAMA_DIR/.git" ]]; then
  echo "Using existing llama.cpp git checkout: $LLAMA_DIR"
  if git -C "$LLAMA_DIR" -c http.version=HTTP/1.1 fetch --depth 1 origin "$LLAMA_REF"; then
    git -C "$LLAMA_DIR" checkout --detach FETCH_HEAD
    echo "$LLAMA_REF" > "$LLAMA_DIR/.mobilecore-llama-ref"
    echo "llama.cpp is ready at $LLAMA_DIR"
    git -C "$LLAMA_DIR" rev-parse --short HEAD
    exit 0
  fi
  echo "git fetch failed; falling back to codeload tarball archive for $LLAMA_REF" >&2
fi

TMP_ARCHIVE="$(mktemp -t llama-cpp-XXXXXX.tar.gz)"
trap 'rm -f "$TMP_ARCHIVE"' EXIT

echo "Downloading llama.cpp archive: $TARBALL_URL"
curl -fSL --retry 3 --retry-delay 2 -o "$TMP_ARCHIVE" "$TARBALL_URL"

rm -rf "$LLAMA_DIR"
mkdir -p "$LLAMA_DIR"
tar -xzf "$TMP_ARCHIVE" -C "$LLAMA_DIR" --strip-components=1
echo "$LLAMA_REF" > "$LLAMA_DIR/.mobilecore-llama-ref"

echo "llama.cpp is ready at $LLAMA_DIR"
echo "${LLAMA_REF:0:10}"
