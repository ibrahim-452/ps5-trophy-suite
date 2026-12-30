#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEPS="$ROOT/.deps"
mkdir -p "$DEPS"

SDK_URL="https://github.com/ps5-payload-dev/sdk/releases/download/v0.42/ps5-payload-sdk.zip"
SDK_SHA="8cfbc7cd5811e719eb4f0c47eea668d3dc7b40bc8ab11c4a5031d40c23ec02da"

PB_URL="https://github.com/ps5-payload-dev/pacbrew-repo/releases/download/v0.40.2/ps5-payload-dev.tar.gz"
PB_SHA="a85f65de418a8e6a898c6c3e3c870d50fff7618a200e4dd59ea9692af6ecec4d"

verify_sha256() {
  local file="$1" expected="$2"
  if command -v sha256sum >/dev/null 2>&1; then
    echo "$expected  $file" | sha256sum -c -
  else
    echo "$expected  $file" | shasum -a 256 -c -
  fi
}

if [[ ! -d "$DEPS/ps5-payload-sdk" ]]; then
  echo "Downloading ps5-payload-sdk v0.42..."
  curl -fsSL "$SDK_URL" -o "$DEPS/ps5-payload-sdk.zip"
  verify_sha256 "$DEPS/ps5-payload-sdk.zip" "$SDK_SHA"
  unzip -q "$DEPS/ps5-payload-sdk.zip" -d "$DEPS"
fi

if [[ ! -d "$DEPS/pacbrew/homebrew" ]]; then
  echo "Downloading pacbrew PS5 dependencies v0.40.2..."
  curl -fsSL "$PB_URL" -o "$DEPS/ps5-pacbrew.tar.gz"
  verify_sha256 "$DEPS/ps5-pacbrew.tar.gz" "$PB_SHA"
  mkdir -p "$DEPS/pacbrew"
  tar -xzf "$DEPS/ps5-pacbrew.tar.gz" -C "$DEPS/pacbrew" --strip-components=3
fi

echo "PS5 SDK & PacBrew dependencies ready in $DEPS"
