#!/bin/bash
set -euo pipefail

export PATH="$HOME/.local/share/cargo/bin:$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
CRATE_DIR="$ROOT_DIR/rust/unring-core"
OUT_DIR="$CRATE_DIR/target/xcode"

if ! command -v cargo >/dev/null 2>&1; then
    echo "error: cargo not found in PATH ($PATH)" >&2
    exit 1
fi

mkdir -p "$OUT_DIR"

if [[ "${CI:-false}" == "true" ]]; then
    echo "Building unring-core (CI portable arm64 release)..."
    cargo build --release --target aarch64-apple-darwin --manifest-path "$CRATE_DIR/Cargo.toml"
    cp "$CRATE_DIR/target/aarch64-apple-darwin/release/libunring_core.a" "$OUT_DIR/libunring_core.a"
else
    echo "Building unring-core (local arm64 release, target-cpu=native)..."
    RUSTFLAGS="-C target-cpu=native" cargo build --release --manifest-path "$CRATE_DIR/Cargo.toml"
    cp "$CRATE_DIR/target/release/libunring_core.a" "$OUT_DIR/libunring_core.a"
fi

echo "Built $OUT_DIR/libunring_core.a"
