#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

# Keep checkout and Cargo paths out of panic messages in the module bytes.
cargo_home="${CARGO_HOME:-$HOME/.cargo}"
export RUSTFLAGS="--remap-path-prefix=$cargo_home=/cargo --remap-path-prefix=$PWD=/source"
export SOURCE_DATE_EPOCH=0
exec cargo build --locked --release --target wasm32-wasip1
